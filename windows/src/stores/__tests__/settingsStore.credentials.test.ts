import { expect, it, vi } from "vitest";
import { migrateLegacySettings } from "../settingsStore";

const { storeCredential, deleteCredential } = vi.hoisted(() => ({ storeCredential: vi.fn(), deleteCredential: vi.fn(async () => {}) }));
vi.mock("../../services/tauriCommands", () => ({ storeCredential, deleteCredential }));

it("moves existing provider and Obsidian keys into keyring before removing plaintext", async () => {
  storeCredential.mockResolvedValue(undefined);
  const migrated = await migrateLegacySettings({
    processing_mode: "local",
    ollama_api_key: "ollama-secret",
    obsidian_api_key: "obsidian-secret",
  });

  expect(storeCredential).toHaveBeenCalledWith("ollama_api_key", "ollama-secret");
  expect(storeCredential).toHaveBeenCalledWith("obsidian_api_key", "obsidian-secret");
  expect(migrated).toEqual({ notulen_provider: "ollama", has_completed_onboarding: true });
});

it("removes plaintext credentials even when keyring migration fails", async () => {
  storeCredential.mockRejectedValue(new Error("keyring unavailable"));
  const migrated = await migrateLegacySettings({ ollama_api_key: "secret" });
  expect(migrated).not.toHaveProperty("ollama_api_key");
});

it("keeps the Ollama provider of installs from before OpenRouter and any explicit choice", async () => {
  expect(await migrateLegacySettings({ processing_mode: "local" })).toMatchObject({ notulen_provider: "ollama" });
  expect(await migrateLegacySettings({ notulen_provider: "lm-studio" })).toMatchObject({ notulen_provider: "lm-studio" });
});

it("defaults a fresh install to OpenRouter", async () => {
  const { DEFAULT_SETTINGS } = await import("../../types");
  expect(DEFAULT_SETTINGS.notulen_provider).toBe("openrouter");
  expect(DEFAULT_SETTINGS.openrouter_model).toBe("mistralai/mistral-large-4-0");
});

it("keeps existing values on migration and a stored install gets an empty usage ledger", async () => {
  const migrated = await migrateLegacySettings({ processing_mode: "local", notulen_provider: "openai", openai_model: "x", usage_ledger: { "2026-11": { notules: 2, requests: 9, cost_usd: 1, unknown_cost_runs: 0 } } });
  expect(migrated).toMatchObject({ notulen_provider: "openai", openai_model: "x", usage_ledger: { "2026-11": { notules: 2 } } });
  const { DEFAULT_SETTINGS } = await import("../../types");
  expect(DEFAULT_SETTINGS.usage_ledger).toEqual({});
});

it("marks existing local installs as onboarded and leaves cloud installs to the wizard", async () => {
  expect(await migrateLegacySettings({ processing_mode: "local", has_completed_onboarding: false })).toMatchObject({ has_completed_onboarding: true });
  expect(await migrateLegacySettings({ processing_mode: "cloud", has_completed_onboarding: false })).toMatchObject({ has_completed_onboarding: false });
});

it("runs a v1 snapshot through the v2, v3 and v4 steps when the store loads", async () => {
  const { useSettingsStore } = await import("../settingsStore");
  const load = async (state: Record<string, unknown>) => {
    localStorage.setItem("settings-store", JSON.stringify({ state, version: 1 }));
    await useSettingsStore.persist.rehydrate();
    return useSettingsStore.getState();
  };
  expect(await load({ processing_mode: "local", notulen_provider: "ollama", has_completed_onboarding: false }))
    .toMatchObject({ notulen_provider: "ollama", has_completed_onboarding: true });
  expect(await load({ processing_mode: "local", has_completed_onboarding: false }))
    .toMatchObject({ notulen_provider: "ollama", has_completed_onboarding: true });
  expect(await load({ processing_mode: "cloud", notulen_provider: "cloud", has_completed_onboarding: false }))
    .toMatchObject({ notulen_provider: "openrouter", has_completed_onboarding: false });
  localStorage.removeItem("settings-store");
});

it("moves a v3 cloud install to local processing with OpenRouter and forgets the server", async () => {
  deleteCredential.mockClear();
  localStorage.setItem("auth-store", JSON.stringify({ state: { isAuthenticated: true } }));
  localStorage.setItem("calendar-store", JSON.stringify({ state: { refreshToken: "ms-refresh" } }));
  const migrated = await migrateLegacySettings({
    processing_mode: "cloud", notulen_provider: "cloud", notulen_fallback_provider: "cloud",
    server_url: "https://n8n.prezent.nl/tstudio/api", ms365_client_id: "client", ms365_tenant_id: "tenant",
    has_completed_onboarding: true, openai_model: "x",
  }, 3);
  expect(migrated).toEqual({ notulen_provider: "openrouter", notulen_fallback_provider: "openrouter", has_completed_onboarding: true, openai_model: "x" });
  for (const key of ["auth_token", "saved_email", "saved_password", "remember_me"]) expect(deleteCredential).toHaveBeenCalledWith(key);
  expect(localStorage.getItem("auth-store")).toBeNull();
  expect(localStorage.getItem("calendar-store")).toBeNull();
});

it("keeps a v3 local install's own choices and does not rerun the v3 steps", async () => {
  storeCredential.mockClear();
  const migrated = await migrateLegacySettings({ processing_mode: "local", notulen_provider: "anthropic", notulen_fallback_provider: "ollama", has_completed_onboarding: false, ollama_api_key: "kept" }, 3);
  expect(migrated).toEqual({ notulen_provider: "anthropic", notulen_fallback_provider: "ollama", has_completed_onboarding: false, ollama_api_key: "kept" });
  expect(storeCredential).not.toHaveBeenCalled();
});

it("still migrates when the credential store refuses to delete", async () => {
  deleteCredential.mockRejectedValue(new Error("not found"));
  expect(await migrateLegacySettings({ processing_mode: "cloud", notulen_provider: "cloud" }, 3)).toEqual({ notulen_provider: "openrouter" });
  deleteCredential.mockResolvedValue(undefined);
});
