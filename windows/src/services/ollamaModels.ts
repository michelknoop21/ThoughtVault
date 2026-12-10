import { invoke } from "@tauri-apps/api/core";
import { rememberReportedPrices } from "./suggestedModels";
import { loadCredential } from "./tauriCommands";

export const OLLAMA_LOCAL_URL = "http://localhost:11434";
export const OLLAMA_CLOUD_URL = "https://ollama.com";

export function isOllamaCloudURL(baseURL: string): boolean {
  try { return new URL(baseURL).origin === OLLAMA_CLOUD_URL; } catch { return false; }
}

/** Remote https endpoint (not localhost, a private LAN address or a bare/.local host): a hosted model with a large context. */
export function isHostedURL(baseURL: string): boolean {
  try {
    const { protocol, hostname } = new URL(baseURL);
    const host = hostname.replace(/^\[|\]$/g, "").toLowerCase();
    if (protocol !== "https:" || !host.includes(".") || host.endsWith(".local") || host.endsWith(".localhost")) return false;
    if (/^(127|10)\./.test(host) || /^192\.168\./.test(host) || /^169\.254\./.test(host) || /^172\.(1[6-9]|2\d|3[01])\./.test(host)) return false;
    return true;
  } catch { return false; }
}

export function isOllamaCloudModel(model: string): boolean {
  const tag = model.split(":")[1];
  return tag === "cloud" || Boolean(tag?.endsWith("-cloud"));
}

export async function isOllamaCompletionModel(baseURL: string, model: string): Promise<boolean> {
  const base = baseURL.trim().replace(/\/+$/, "").replace(/\/v1$/, "");
  try {
    const response = await invoke<{ status: number; body: string }>("proxy_request", {
      request: { url: `${base}/api/show`, method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ model }), timeout_seconds: 10 },
    });
    const capabilities = response.status === 200 ? JSON.parse(response.body).capabilities : null;
    return Array.isArray(capabilities) && capabilities.includes("completion");
  } catch { return false; }
}

export async function fetchOllamaModels(baseURL: string, mode: "all" | "lm-studio" | "ollama-local" = "all"): Promise<string[]> {
  const url = new URL(baseURL);
  if (!["http:", "https:"].includes(url.protocol)) throw new Error("Vul een HTTP- of HTTPS-adres in.");
  const base = baseURL.trim().replace(/\/+$/, "").replace(/\/v1$/, "");
  const key = isOllamaCloudURL(baseURL) ? await loadCredential("ollama_api_key") : null;
  for (const path of mode === "lm-studio" ? ["/v1/models"] : mode === "ollama-local" ? ["/api/tags"] : ["/v1/models", "/api/tags"]) {
    try {
      const response = await invoke<{ status: number; body: string }>("proxy_request", {
        request: { url: `${base}${path}`, method: "GET", headers: key ? { Authorization: `Bearer ${key}` } : {}, body: null, timeout_seconds: 10 },
      });
      if (response.status !== 200) continue;
      const body = JSON.parse(response.body);
      const rows: unknown[] = path === "/v1/models" ? body.data : body.models;
      if (!Array.isArray(rows)) continue;
      if (path === "/v1/models") rememberReportedPrices(baseURL, rows);
      const names = rows.flatMap(row => {
        if (typeof row !== "object" || row === null) return [];
        const item = row as Record<string, unknown>;
        const name = path === "/v1/models" ? item.id : item.name;
        if (typeof name !== "string" || !name.trim()) return [];
        if (mode === "ollama-local" && (item.remote_host || item.remote_model || isOllamaCloudModel(name))) return [];
        return [name];
      });
      if (names.length) return [...new Set(names)].sort();
    } catch { /* The native Ollama list is the fallback for older servers. */ }
  }
  throw new Error("Geen modellen opgehaald. Controleer het adres, de server en voor cloud je API-sleutel.");
}
