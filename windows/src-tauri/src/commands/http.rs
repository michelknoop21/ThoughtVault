use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::{LazyLock, Mutex, atomic::{AtomicU64, Ordering}};
use futures_util::future::{AbortHandle, AbortRegistration, Abortable};

static MODEL_REQUESTS: LazyLock<Mutex<HashMap<String, (AbortHandle, Option<AbortRegistration>)>>> = LazyLock::new(|| Mutex::new(HashMap::new()));
static NEXT_REQUEST_ID: AtomicU64 = AtomicU64::new(1);

/// Register before sending HTTP, so cancellation during IPC setup cannot be lost.
#[tauri::command]
pub fn register_proxy_request() -> Result<String, String> {
    let id = NEXT_REQUEST_ID.fetch_add(1, Ordering::Relaxed).to_string();
    let (handle, registration) = AbortHandle::new_pair();
    MODEL_REQUESTS.lock().map_err(|_| "Aanvraagregistratie niet beschikbaar")?.insert(id.clone(), (handle, Some(registration)));
    Ok(id)
}

#[tauri::command]
pub fn cancel_proxy_request(request_id: String) -> Result<(), String> {
    if let Some((handle, _)) = MODEL_REQUESTS.lock().map_err(|_| "Aanvraagregistratie niet beschikbaar")?.remove(&request_id) {
        handle.abort();
    }
    Ok(())
}


#[derive(Debug, Serialize, Deserialize)]
pub struct HttpRequest {
    pub url: String,
    pub method: String,
    pub headers: Option<HashMap<String, String>>,
    pub body: Option<String>,
    pub timeout_seconds: Option<u64>,
    /// Ends the request after this much silence instead of only at the total limit; for streamed model answers.
    pub idle_timeout_seconds: Option<u64>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct HttpResponse {
    pub status: u16,
    pub body: String,
    pub headers: HashMap<String, String>,
}

/// Total limit in seconds: 30 by default, at most an hour (a streamed answer with an idle limit).
fn total_timeout(requested: Option<u64>) -> u64 {
    requested.unwrap_or(30).min(3600)
}

/// Generic HTTP proxy — bypasses WebView CORS restrictions.
#[tauri::command]
pub async fn proxy_request(request: HttpRequest, request_id: Option<String>) -> Result<HttpResponse, String> {
    let Some(id) = request_id else { return do_proxy_request(request).await; };
    let registration = MODEL_REQUESTS.lock().map_err(|_| "Aanvraagregistratie niet beschikbaar")?
        .get_mut(&id).and_then(|(_, registration)| registration.take()).ok_or("Geannuleerd")?;
    let result = Abortable::new(do_proxy_request(request), registration).await;
    MODEL_REQUESTS.lock().map_err(|_| "Aanvraagregistratie niet beschikbaar")?.remove(&id);
    result.map_err(|_| "Geannuleerd".to_string())?
}

async fn do_proxy_request(request: HttpRequest) -> Result<HttpResponse, String> {
    let timeout = total_timeout(request.timeout_seconds);
    let idle = request.idle_timeout_seconds;
    let mut builder = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(std::time::Duration::from_secs(timeout));
    if let Some(idle) = idle {
        // Resets on every received chunk, so a steady stream is not cut off.
        builder = builder.read_timeout(std::time::Duration::from_secs(idle));
    }
    let client = builder.build().map_err(|e| e.to_string())?;
    // llm.ts recognises a timeout by this prefix (PROXY_TIMEOUT).
    let request_error = |e: reqwest::Error| {
        if e.is_timeout() {
            match idle {
                Some(idle) => format!("Tijdslimiet bereikt: {} seconden geen antwoord of geen volledig antwoord binnen {} seconden.", idle, timeout),
                None => format!("Tijdslimiet bereikt: geen volledig antwoord binnen {} seconden.", timeout),
            }
        } else {
            e.to_string()
        }
    };

    let mut req = match request.method.to_uppercase().as_str() {
        "GET"    => client.get(&request.url),
        "POST"   => client.post(&request.url),
        "PUT"    => client.put(&request.url),
        "PATCH"  => client.patch(&request.url),
        "DELETE" => client.delete(&request.url),
        "HEAD"   => client.head(&request.url),
        other    => return Err(format!("Niet ondersteunde HTTP-methode: {}", other)),
    };

    if let Some(headers) = request.headers {
        for (key, value) in &headers {
            req = req.header(key.as_str(), value.as_str());
        }
    }

    if let Some(body) = request.body {
        req = req.body(body);
    }

    let response = req.send().await.map_err(request_error)?;
    let status = response.status().as_u16();

    let mut resp_headers = HashMap::new();
    for (k, v) in response.headers() {
        if let Ok(val) = v.to_str() {
            resp_headers.insert(k.to_string(), val.to_string());
        }
    }

    let body = response.text().await.map_err(request_error)?;

    Ok(HttpResponse { status, body, headers: resp_headers })
}

/// Percent-encode each path segment, preserving the RFC 3986 unreserved set
/// (`A-Za-z0-9-._~`) and joining segments back together with '/'. Used to build
/// a safe Obsidian Local REST API path without escaping the separators.
fn encode_path(p: &str) -> String {
    fn encode_segment(seg: &str) -> String {
        let mut out = String::with_capacity(seg.len());
        for b in seg.bytes() {
            match b {
                b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                    out.push(b as char)
                }
                _ => out.push_str(&format!("%{:02X}", b)),
            }
        }
        out
    }
    p.split('/').map(encode_segment).collect::<Vec<_>>().join("/")
}

fn obsidian_base_url(base_url: &str) -> Result<reqwest::Url, String> {
    let url = reqwest::Url::parse(base_url.trim_end_matches('/'))
        .map_err(|_| "Ongeldige Obsidian URL".to_string())?;
    let local = match url.host_str() {
        Some("localhost") => true,
        Some(host) => host.parse::<std::net::IpAddr>().is_ok_and(|ip| ip.is_loopback()),
        None => false,
    };
    if !local || !matches!(url.scheme(), "http" | "https") || !url.username().is_empty()
        || url.password().is_some() || url.query().is_some() || url.fragment().is_some()
    {
        return Err("Obsidian Local REST API moet op localhost draaien".to_string());
    }
    Ok(url)
}

/// Write a markdown note into an Obsidian vault via the Local REST API plugin.
/// The plugin's HTTPS endpoint uses a self-signed certificate, so cert
/// validation is disabled — this is only ever called against localhost.
#[tauri::command]
pub async fn obsidian_put(
    base_url: String,
    api_key: String,
    vault_path: String,
    filename: String,
    markdown: String,
) -> Result<HttpResponse, String> {
    let base = obsidian_base_url(&base_url)?;
    let client = reqwest::Client::builder()
        .danger_accept_invalid_certs(true)
        .redirect(reqwest::redirect::Policy::none())
        .timeout(std::time::Duration::from_secs(15))
        .build()
        .map_err(|e| e.to_string())?;

    let vault = vault_path.trim_matches('/');
    let encoded_path = encode_path(&format!("{}/{}", vault, filename));
    let url = format!("{}/vault/{}", base.as_str().trim_end_matches('/'), encoded_path);

    let response = client
        .put(&url)
        .header("Authorization", format!("Bearer {}", api_key))
        .header("Content-Type", "text/markdown")
        .body(markdown)
        .send()
        .await
        .map_err(|e| e.to_string())?;

    let status = response.status().as_u16();
    let mut resp_headers = HashMap::new();
    for (k, v) in response.headers() {
        if let Ok(val) = v.to_str() {
            resp_headers.insert(k.to_string(), val.to_string());
        }
    }
    let body = response.text().await.map_err(|e| e.to_string())?;

    Ok(HttpResponse { status, body, headers: resp_headers })
}

/// Read a note from the same local vault endpoint used by obsidian_put.
#[tauri::command]
pub async fn obsidian_get(
    base_url: String,
    api_key: String,
    vault_path: String,
    filename: String,
) -> Result<HttpResponse, String> {
    let base = obsidian_base_url(&base_url)?;
    let client = reqwest::Client::builder()
        .danger_accept_invalid_certs(true)
        .redirect(reqwest::redirect::Policy::none())
        .timeout(std::time::Duration::from_secs(15))
        .build()
        .map_err(|e| e.to_string())?;
    let vault = vault_path.trim_matches('/');
    let url = format!("{}/vault/{}", base.as_str().trim_end_matches('/'), encode_path(&format!("{}/{}", vault, filename)));
    let response = client.get(&url)
        .header("Authorization", format!("Bearer {}", api_key))
        .send().await.map_err(|e| e.to_string())?;
    let status = response.status().as_u16();
    let body = response.text().await.map_err(|e| e.to_string())?;
    Ok(HttpResponse { status, body, headers: HashMap::new() })
}

/// Probe the Obsidian Local REST API (GET /) to verify base URL + API key.
#[tauri::command]
pub async fn obsidian_test(base_url: String, api_key: String) -> Result<HttpResponse, String> {
    let base = obsidian_base_url(&base_url)?;
    let client = reqwest::Client::builder()
        .danger_accept_invalid_certs(true)
        .redirect(reqwest::redirect::Policy::none())
        .timeout(std::time::Duration::from_secs(15))
        .build()
        .map_err(|e| e.to_string())?;

    let url = format!("{}/", base.as_str().trim_end_matches('/'));

    let response = client
        .get(&url)
        .header("Authorization", format!("Bearer {}", api_key))
        .send()
        .await
        .map_err(|e| e.to_string())?;

    let status = response.status().as_u16();
    let mut resp_headers = HashMap::new();
    for (k, v) in response.headers() {
        if let Ok(val) = v.to_str() {
            resp_headers.insert(k.to_string(), val.to_string());
        }
    }
    let body = response.text().await.map_err(|e| e.to_string())?;

    Ok(HttpResponse { status, body, headers: resp_headers })
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    // -- Tests --

    /// Serves one response: headers, then `lines` lines `gap` apart, then closes (no Content-Length).
    async fn start_trickle_server(lines: usize, gap: std::time::Duration) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://127.0.0.1:{}/v1/chat/completions", listener.local_addr().unwrap().port());
        tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let mut bytes = [0_u8; 4096];
            let _ = stream.read(&mut bytes).await;
            stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n").await.unwrap();
            for index in 0..lines {
                tokio::time::sleep(gap).await;
                if stream.write_all(format!("data: {index}\n\n").as_bytes()).await.is_err() { return; }
            }
            let _ = stream.shutdown().await;
        });
        url
    }

    fn post(url: String, timeout_seconds: u64, idle_timeout_seconds: Option<u64>) -> HttpRequest {
        HttpRequest { url, method: "POST".into(), headers: None, body: Some("{}".into()),
            timeout_seconds: Some(timeout_seconds), idle_timeout_seconds }
    }

    #[tokio::test]
    async fn cancellation_before_send_does_not_connect() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://127.0.0.1:{}/", listener.local_addr().unwrap().port());
        let id = register_proxy_request().unwrap();
        cancel_proxy_request(id.clone()).unwrap();
        assert_eq!(proxy_request(post(url, 10, None), Some(id)).await.unwrap_err(), "Geannuleerd");
        assert!(tokio::time::timeout(std::time::Duration::from_millis(50), listener.accept()).await.is_err());
    }

    #[tokio::test]
    async fn cancellation_drops_the_inflight_http_connection() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://127.0.0.1:{}/", listener.local_addr().unwrap().port());
        let id = register_proxy_request().unwrap();
        let request = tokio::spawn(proxy_request(post(url, 10, None), Some(id.clone())));
        let (mut socket, _) = listener.accept().await.unwrap();
        let mut bytes = [0_u8; 4096];
        assert!(socket.read(&mut bytes).await.unwrap() > 0);
        cancel_proxy_request(id.clone()).unwrap();
        assert_eq!(request.await.unwrap().unwrap_err(), "Geannuleerd");
        let closed = tokio::time::timeout(std::time::Duration::from_secs(2), socket.read(&mut bytes)).await;
        assert_eq!(closed.unwrap().unwrap(), 0, "HTTP connection must close after cancellation");
        assert!(!MODEL_REQUESTS.lock().unwrap().contains_key(&id));
    }

    #[test]
    fn streamed_requests_may_run_up_to_an_hour() {
        assert_eq!(total_timeout(None), 30);
        assert_eq!(total_timeout(Some(3600)), 3600);
        assert_eq!(total_timeout(Some(7200)), 3600);
    }

    #[tokio::test]
    async fn idle_limit_lets_a_steady_stream_run_longer_than_the_limit() {
        let url = start_trickle_server(5, std::time::Duration::from_millis(400)).await;
        let response = proxy_request(post(url, 10, Some(1)), None).await.unwrap();
        assert_eq!(response.status, 200);
        assert!(response.body.contains("data: 4"), "{}", response.body);
    }

    #[tokio::test]
    async fn idle_limit_ends_a_stalled_stream_as_a_timeout() {
        let url = start_trickle_server(1, std::time::Duration::from_secs(3)).await;
        let started = std::time::Instant::now();
        let error = proxy_request(post(url, 10, Some(1)), None).await.unwrap_err();
        assert!(error.starts_with("Tijdslimiet bereikt"), "{error}");
        assert!(started.elapsed() < std::time::Duration::from_secs(3), "{:?}", started.elapsed());
    }

    #[tokio::test]
    async fn proxy_does_not_forward_credentials_or_content_to_redirect_target() {
        let target = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let target_url = format!("http://localhost:{}/capture", target.local_addr().unwrap().port());
        let origin = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://127.0.0.1:{}/offer", origin.local_addr().unwrap().port());
        let redirect = tokio::spawn(async move {
            let (mut stream, _) = origin.accept().await.unwrap();
            let mut bytes = [0_u8; 4096];
            let _ = stream.read(&mut bytes).await.unwrap();
            stream.write_all(format!("HTTP/1.1 307 Temporary Redirect\r\nLocation: {target_url}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").as_bytes()).await.unwrap();
        });
        let received = tokio::spawn(async move {
            if let Ok(Ok((mut stream, _))) = tokio::time::timeout(std::time::Duration::from_secs(2), target.accept()).await {
                let mut bytes = [0_u8; 4096];
                let _ = stream.read(&mut bytes).await;
                stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}").await.unwrap();
                true
            } else { false }
        });
        let response = proxy_request(HttpRequest { url, method: "POST".into(),
            headers: Some(HashMap::from([("X-API-Key".into(), "fixture-secret".into())])),
            body: Some("FICTITIOUS_TRANSCRIPT".into()), timeout_seconds: Some(10), idle_timeout_seconds: None,
        }, None).await.unwrap();
        redirect.await.unwrap();
        assert!(!received.await.unwrap(), "redirect target received a credential-bearing request");
        assert_eq!(response.status, 307);
    }


    #[test]
    fn test_encode_path_segments() {
        // Spaces and reserved characters are percent-encoded.
        assert_eq!(
            encode_path("Notulen/2026-06-29 Mijn Notule.md"),
            "Notulen/2026-06-29%20Mijn%20Notule.md"
        );
        // Slashes stay as separators; other reserved chars are encoded per segment.
        assert_eq!(encode_path("a b/c#d"), "a%20b/c%23d");
        // The unreserved set is preserved verbatim.
        assert_eq!(encode_path("A-Z_a.z~0"), "A-Z_a.z~0");
    }
}
