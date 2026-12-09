import { invoke } from "@tauri-apps/api/core";
import { openRouterKeyModels } from "./openRouterModels";
import { loadCredential } from "./tauriCommands";

export type HostedProvider = "openrouter" | "openai" | "anthropic";

const LISTS = {
  openai: { url: "https://api.openai.com/v1/models", headers: (key: string): Record<string, string> => ({ Authorization: `Bearer ${key}` }) },
  anthropic: { url: "https://api.anthropic.com/v1/models?limit=100", headers: (key: string): Record<string, string> => ({ "x-api-key": key, "anthropic-version": "2023-06-01" }) },
};

/** The list also holds embedding, audio and image models; keep chat models, like HostedProviderConfig on macOS. */
const isChatModel = (id: string) => /^(gpt-|o)/.test(id) && !/audio|image|realtime|transcribe|tts/.test(id);

/**
 * Ids of the models the key may use; [] without a key or answer. `typedKey` is a key that is not stored yet.
 * The price cap is applied by `modelChoices`.
 */
export async function hostedKeyModels(provider: HostedProvider, typedKey = ""): Promise<string[]> {
  if (provider === "openrouter") return openRouterKeyModels(undefined, typedKey);
  try {
    const key = typedKey || await loadCredential(`${provider}_api_key`);
    if (!key) return [];
    const { url, headers } = LISTS[provider];
    const response = await invoke<{ status: number; body: string }>("proxy_request", {
      request: { url, method: "GET", headers: headers(key), body: null, timeout_seconds: 10 },
    });
    if (response.status !== 200) return [];
    const rows: unknown = JSON.parse(response.body).data;
    if (!Array.isArray(rows)) return [];
    const ids = rows.map(row => (row as { id?: unknown })?.id).filter((id): id is string => typeof id === "string" && id.length > 0);
    return provider === "openai" ? ids.filter(isChatModel).sort() : ids;
  } catch {
    return [];
  }
}
