use std::{
    fs,
    io::{self, Read, Write},
    path::PathBuf,
    time::Duration,
};

pub const ORIGIN: &str = "chrome-extension://ndkolbjpmoclmgfgjkackppbjighiabf/";
// Populate after the stores have assigned the extension IDs.
const STORES: &[(&str, &str)] = &[];
fn origins() -> Vec<String> {
    if STORES.is_empty() {
        return vec![ORIGIN.to_owned()];
    }
    STORES
        .iter()
        .map(|(_, id)| format!("chrome-extension://{id}/"))
        .collect()
}

pub fn allowed(origin: &str) -> bool {
    origins().iter().any(|o| o == origin)
}

pub fn active(id: &str) -> bool {
    let calls: Vec<_> = voys_status()
        .into_iter()
        .filter(|(_, s)| s != "idle")
        .collect();
    calls.len() == 1 && calls[0].1 == format!("active:{id}")
}

const BROWSERS: [&str; 2] = ["chrome", "edge"];

fn directory() -> io::Result<PathBuf> {
    Ok(dirs::data_local_dir()
        .ok_or_else(|| io::Error::other("Geen lokale opslag"))?
        .join(env!("TV_APP_IDENTIFIER"))
        .join("voys"))
}

fn valid(state: &str) -> bool {
    state == "idle"
        || state.split_once(':').is_some_and(|(phase, id)| {
            matches!(phase, "active" | "hold")
                && id.len() == 36
                && id.bytes().enumerate().all(|(i, b)| {
                    if matches!(i, 8 | 13 | 18 | 23) {
                        b == b'-'
                    } else {
                        b.is_ascii_hexdigit()
                    }
                })
        })
}

pub fn bridge() -> io::Result<()> {
    let dir = directory()?;
    let mut input = io::stdin().lock();
    loop {
        let mut size = [0; 4];
        input.read_exact(&mut size)?;
        let len = u32::from_le_bytes(size) as usize;
        if !(1..=64).contains(&len) {
            return Ok(());
        }
        let mut bytes = [0; 64];
        input.read_exact(&mut bytes[..len])?;
        let message: &str = serde_json::from_slice(&bytes[..len])?;
        let Some((browser, state)) = message.split_once(':') else {
            return Ok(());
        };
        if !BROWSERS.contains(&browser) || !valid(state) {
            return Ok(());
        }
        if !dir.join("enabled").exists() {
            continue;
        }
        let mut file = tempfile::NamedTempFile::new_in(&dir)?;
        file.write_all(state.as_bytes())?;
        file.persist(dir.join(browser))?;
    }
}

#[tauri::command]
pub fn voys_status() -> Vec<(String, String)> {
    let Ok(dir) = directory() else { return vec![] };
    BROWSERS
        .into_iter()
        .filter_map(|browser| {
            let file = dir.join(browser);
            if file.metadata().ok()?.modified().ok()?.elapsed().ok()? > Duration::from_millis(2500)
            {
                return None;
            }
            let state = fs::read_to_string(file).ok()?;
            valid(&state).then(|| (browser.to_owned(), state))
        })
        .collect()
}

#[tauri::command]
pub fn voys_install(browser: String) -> Result<(), String> {
    let (_, id) = STORES
        .iter()
        .find(|(name, _)| *name == browser)
        .ok_or("De extensie is nog niet gepubliceerd.")?;
    let (exe, base) = match browser.as_str() {
        "Chrome" => ("chrome.exe", "https://chromewebstore.google.com/detail/"),
        "Edge" => (
            "msedge.exe",
            "https://microsoftedge.microsoft.com/addons/detail/",
        ),
        _ => return Err("Onbekende browser".into()),
    };
    let path = ["ProgramFiles", "ProgramFiles(x86)", "LOCALAPPDATA"]
        .iter()
        .filter_map(std::env::var_os)
        .map(|dir| {
            PathBuf::from(dir)
                .join(if browser == "Chrome" {
                    "Google/Chrome/Application"
                } else {
                    "Microsoft/Edge/Application"
                })
                .join(exe)
        })
        .find(|path| path.is_file())
        .ok_or("Browser niet gevonden")?;
    std::process::Command::new(path)
        .arg(format!("{base}{id}"))
        .spawn()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn voys_configure(enabled: bool) -> Result<(Vec<String>, Vec<String>), String> {
    configure(enabled)
        .map(|installed| {
            (
                installed,
                STORES.iter().map(|(name, _)| name.to_string()).collect(),
            )
        })
        .map_err(|e| e.to_string())
}

fn configure(enabled: bool) -> io::Result<Vec<String>> {
    let dir = directory()?;
    let flag = dir.join("enabled");
    if !enabled {
        if flag.exists() {
            fs::remove_file(flag)?;
        }
        return Ok(vec![]);
    }
    fs::create_dir_all(&dir)?;
    let manifest = dir.join("ai.thoughtvault.voys.json");
    fs::write(
        &manifest,
        serde_json::to_vec(&serde_json::json!({
            "name":"ai.thoughtvault.voys", "type":"stdio", "description":"ThoughtVault",
            "path": std::env::current_exe()?, "allowed_origins":origins()
        }))?,
    )?;
    #[cfg(not(windows))]
    let installed = Vec::new();
    #[cfg(windows)]
    let mut installed = Vec::new();
    #[cfg(windows)]
    {
        use std::{os::windows::process::CommandExt, process::Command};
        let reg = PathBuf::from(
            std::env::var_os("SystemRoot").ok_or_else(|| io::Error::other("SystemRoot"))?,
        )
        .join("System32/reg.exe");
        for (name, key, exe) in [
            ("Chrome", r"Google\Chrome", "chrome.exe"),
            ("Edge", r"Microsoft\Edge", "msedge.exe"),
        ] {
            let run = || {
                let mut cmd = Command::new(&reg);
                cmd.creation_flags(0x08000000);
                cmd
            };
            if ["HKCU", "HKLM"].iter().any(|root| {
                run()
                    .args([
                        "query",
                        &format!(
                            r"{root}\Software\Microsoft\Windows\CurrentVersion\App Paths\{exe}"
                        ),
                    ])
                    .output()
                    .is_ok_and(|o| o.status.success())
            }) {
                if !run()
                    .args([
                        "add",
                        &format!(r"HKCU\Software\{key}\NativeMessagingHosts\ai.thoughtvault.voys"),
                        "/ve",
                        "/t",
                        "REG_SZ",
                        "/d",
                    ])
                    .arg(&manifest)
                    .arg("/f")
                    .output()?
                    .status
                    .success()
                {
                    return Err(io::Error::other("Browserkoppeling mislukt"));
                }
                installed.push(name.to_owned());
            }
        }
    }
    fs::write(flag, b"")?;
    Ok(installed)
}

#[test]
fn accepts_only_call_status() {
    assert!(valid("idle"));
    assert!(valid("active:12345678-1234-1234-1234-123456789abc"));
    for state in [
        "hold:",
        "active:0612345678",
        "idle:extra",
        "record",
        "hold:------------------------------------",
    ] {
        assert!(!valid(state));
    }
}
