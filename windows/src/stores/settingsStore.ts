import { create } from "zustand";
import { persist } from "zustand/middleware";
import type { AppSettings } from "../types";
import { DEFAULT_SETTINGS } from "../types";
import { deleteCredential, storeCredential } from "../services/tauriCommands";

export async function migrateLegacySettings(value: unknown, version = 0): Promise<Record<string, unknown>> {
  const state = { ...(value as Record<string, unknown>) };
  if (version < 3) {
    for (const key of ["ollama_api_key", "obsidian_api_key"]) {
      const secret = state[key];
      if (typeof secret === "string" && secret) {
        try { await storeCredential(key, secret); }
        catch { console.warn(`Sleutel ${key} kon niet naar de Windows-kluis worden verplaatst; voer deze opnieuw in.`); }
      }
      delete state[key];
    }
    // Installs from before OpenRouter existed keep the provider they had (the default then was Ollama).
    if (!state.notulen_provider) state.notulen_provider = "ollama";
    // The wizard used to run in cloud mode only; local installs that exist already never see it now.
    if (state.processing_mode !== "cloud") state.has_completed_onboarding = true;
  }
  if (version < 4) {
    // The ThoughtVault server is gone: a "cloud" choice becomes OpenRouter, the default provider.
    if (state.notulen_provider === "cloud") state.notulen_provider = "openrouter";
    if (state.notulen_fallback_provider === "cloud") state.notulen_fallback_provider = "openrouter";
    for (const key of ["processing_mode", "server_url", "ms365_client_id", "ms365_tenant_id"]) delete state[key];
    await forgetServerLogin();
  }
  return state;
}

/** Removes the server login and the Microsoft 365 calendar tokens that older versions kept. */
async function forgetServerLogin(): Promise<void> {
  for (const key of ["auth_token", "saved_email", "saved_password", "remember_me"]) {
    await deleteCredential(key).catch(() => {});
  }
  try {
    localStorage.removeItem("auth-store");
    localStorage.removeItem("calendar-store");
  } catch { /* nothing stored */ }
}

interface SettingsState extends AppSettings {
  updateSettings: (settings: Partial<AppSettings>) => void;
  setHasCompletedOnboarding: (value: boolean) => void;
}

export const useSettingsStore = create<SettingsState>()(
  persist(
    (set) => ({
      ...DEFAULT_SETTINGS,
      updateSettings: (settings) => set((state) => ({ ...state, ...settings })),
      setHasCompletedOnboarding: (value) =>
        set({ has_completed_onboarding: value }),
    }),
    {
      name: "settings-store",
      version: 4,
      migrate: migrateLegacySettings,
    }
  )
);
