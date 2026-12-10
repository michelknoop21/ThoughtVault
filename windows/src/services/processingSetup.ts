import { invoke } from "@tauri-apps/api/core";
import { CLOUD_STT_PRESETS, cloudSttChoices, type AppSettings } from "../types";
import { fetchOllamaModels, isOllamaCloudModel, isOllamaCloudURL, isOllamaCompletionModel } from "./ollamaModels";
import { openRouterKeyCatalog } from "./openRouterModels";
import { isWithinCap, priceOf, pricePerToken, suggestedModels } from "./suggestedModels";
import { loadCredential } from "./tauriCommands";

export type LocalSetup = { patch: Partial<AppSettings> } | { reason: string };

export function onThisDevice(address: string): boolean {
  try {
    const { protocol, hostname } = new URL(address);
    return ["http:", "https:"].includes(protocol) && ["localhost", "127.0.0.1", "[::1]"].includes(hostname);
  } catch { return false; }
}

export function minutesDestination(provider: AppSettings["notulen_provider"], settings: AppSettings): string {
  switch (provider) {
    case "openrouter": return "Via OpenRouter";
    case "openai": return "Via OpenAI";
    case "anthropic": return "Via Anthropic";
    case "ollama":
      if (isOllamaCloudURL(settings.ollama_url) || isOllamaCloudModel(settings.ollama_model)) return "Via Ollama Cloud";
      return onThisDevice(settings.ollama_url) ? "Op deze pc" : "Via je Ollama-server";
    case "lm-studio":
      return onThisDevice(settings.lm_studio_url) ? "Op deze pc" : "Via je LM Studio-server";
  }
}

export async function currentDestinations(settings: AppSettings): Promise<[string, string]> {
  const credential = async (key: string) => Boolean(await loadCredential(key).catch(() => null));
  const speech = CLOUD_STT_PRESETS[settings.cloud_stt_provider] ?? CLOUD_STT_PRESETS.openai;
  const localModel = settings.transcription_engine === "whisper"
    && await invoke<{ exists: boolean }>("whisper_model_status", { modelId: settings.whisper_model }).catch(() => null);
  const localMinutes = settings.notulen_provider === "ollama" || settings.notulen_provider === "lm-studio";
  const minutesKey = settings.notulen_provider === "ollama" ? "ollama_api_key" : `${settings.notulen_provider}_api_key`;
  const hasMinutes = localMinutes && (settings.notulen_provider !== "ollama" || !isOllamaCloudURL(settings.ollama_url))
    || await credential(minutesKey);
  const canTranscribe = settings.cloud_stt_provider !== "custom"
    || Boolean(settings.cloud_stt_base_url.trim() && settings.cloud_stt_model.trim());
  return [
    settings.transcription_engine === "whisper" ? (localModel && localModel.exists ? "Op deze pc" : "Nog instellen")
      : canTranscribe && await credential(speech.credentialKey)
        ? settings.cloud_stt_provider === "custom"
          ? (onThisDevice(settings.cloud_stt_base_url) ? "Op deze pc" : "Via je eigen server")
          : `Via ${speech.label}`
        : "Nog instellen",
    hasMinutes ? minutesDestination(settings.notulen_provider, settings) : "Nog instellen",
  ];
}

export async function checkLocalSetup(settings: AppSettings): Promise<LocalSetup> {
  const speech = await invoke<{ exists: boolean }>("whisper_model_status", { modelId: settings.whisper_model }).catch(() => null);
  if (!speech) return { reason: "De lokale transcriptie kon niet worden gecontroleerd." };
  if (!speech.exists) return { reason: "Er staat nog geen lokaal model voor het uitschrijven klaar. Download een model bij Zelf modellen kiezen." };

  const servers = [
    { provider: "ollama", url: settings.ollama_url, model: settings.ollama_model },
    { provider: "lm-studio", url: settings.lm_studio_url, model: settings.lm_studio_model },
  ] as const;
  const preferred = settings.notulen_provider === "lm-studio" ? [...servers].reverse() : servers;
  const checks = await Promise.all(preferred.map(async ({ provider, url, model }) => {
    if (!model || !onThisDevice(url)) return false;
    const names = await fetchOllamaModels(url, provider === "ollama" ? "ollama-local" : "lm-studio").catch((): string[] => []);
    if (provider === "lm-studio") return names.includes(model);
    const installed = names.includes(model) || !model.includes(":") && names.includes(`${model}:latest`);
    return installed && await isOllamaCompletionModel(url, model);
  }));
  const ready = preferred.find((_, index) => checks[index]);
  if (!ready) return { reason: "Er is geen bereikbaar lokaal model voor notulen. Controleer je model en start Ollama of LM Studio." };
  return { patch: { transcription_engine: "whisper", notulen_provider: ready.provider, notulen_fallback_provider: "" } };
}

export async function checkOpenRouterSetup(key: string, settings: AppSettings) {
  const [speechModels, textModels] = await Promise.all([
    openRouterKeyCatalog(key, "transcription"),
    openRouterKeyCatalog(key),
  ]);
  if (!speechModels.length) throw new Error("Deze sleutel heeft geen model voor het uitschrijven. Geef de sleutel toegang tot een transcriptiemodel of gebruik een andere sleutel.");
  const speechIDs = speechModels.map(model => model.id);
  const speech = speechIDs.includes(settings.cloud_stt_model) && settings.cloud_stt_provider === "openrouter"
    ? settings.cloud_stt_model : cloudSttChoices("openrouter", speechIDs)[0];
  const allowed = textModels.filter(model => {
    const prices = [priceOf(model.id), pricePerToken(model.pricing)].filter(price => price !== undefined);
    return prices.length > 0 && prices.every(isWithinCap);
  }).map(model => model.id).sort();
  const minutes = [settings.openrouter_model, ...suggestedModels("openrouter"), ...allowed].find(model => allowed.includes(model));
  if (!minutes) throw new Error("Deze sleutel heeft geen model voor notulen binnen de prijsgrens. Geef de sleutel toegang tot een geschikt model of gebruik een andere sleutel.");
  const patch: Partial<AppSettings> = {
    transcription_engine: "cloud_api", cloud_stt_provider: "openrouter", cloud_stt_model: speech,
    notulen_provider: "openrouter", openrouter_model: minutes, notulen_fallback_provider: "",
  };
  return { patch, textModels };
}
