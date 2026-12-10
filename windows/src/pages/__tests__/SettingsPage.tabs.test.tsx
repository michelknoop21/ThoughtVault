import { expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";

vi.mock("@tauri-apps/api/core", () => ({
  invoke: vi.fn(async (cmd: string) => cmd === "whisper_model_status" ? { exists: false } : null),
}));
vi.mock("@tauri-apps/api/event", () => ({ listen: vi.fn(async () => () => {}) }));
vi.mock("@tauri-apps/api/app", () => ({ getVersion: vi.fn(async () => "1.0.0") }));
vi.mock("../../services/tauriCommands", () => ({
  loadCredential: vi.fn(async () => null),
  storeCredential: vi.fn(async () => {}),
  deleteCredential: vi.fn(async () => {}),
}));

import { SettingsPage } from "../SettingsPage";
import { invoke } from "@tauri-apps/api/core";
import { loadCredential } from "../../services/tauriCommands";
import { useSettingsStore } from "../../stores/settingsStore";
import { DEFAULT_SETTINGS } from "../../types";

// One heading per tab; guards the per-tab split against dropped or miswired tabs.
const TABS: [string, string][] = [
  ["Opnemen", "Systeeminstellingen openen"],
  ["Uitschrijven en notulen", "Opname uitschrijven"],
  ["Profielen en opmaak", "Standaard notulentemplate"],
  ["Opslag en koppelingen", "Obsidian-koppeling"],
  ["App en ondersteuning", "Probleem melden of suggestie"],
];

it("renders every settings tab with its own content", async () => {
  const container = document.createElement("div");
  document.body.appendChild(container);
  const root = createRoot(container);
  await act(async () => { root.render(<MemoryRouter><SettingsPage /></MemoryRouter>); });
  expect([...container.querySelectorAll(".settings-tabs button")].map(b => b.textContent)).not.toContain("Agenda");
  for (const [name, marker] of TABS) {
    const button = [...container.querySelectorAll<HTMLButtonElement>(".settings-tabs button")].find(b => b.textContent === name)!;
    await act(async () => { button.click(); });
    expect(container.innerHTML, name).toContain(marker);
    if (name === "Profielen en opmaak") {
      expect(container.textContent).toContain("Profiel opslaan");
      expect(container.textContent).toContain("Onboarding opnieuw doorlopen");
    }
    if (name === "App en ondersteuning") {
      const trigger = container.querySelector<HTMLButtonElement>('[aria-label="Feedback openen"]')!;
      trigger.focus();
      await act(async () => { trigger.click(); });
      const dialog = container.querySelector<HTMLDialogElement>('dialog[aria-label="Feedback"]')!;
      expect(dialog.open).toBe(true);
      await act(async () => { dialog.dispatchEvent(new Event("cancel", { bubbles: true, cancelable: true })); });
      expect(container.querySelector('dialog')).toBeNull();
      expect(document.activeElement).toBe(trigger);
    }
    if (name === "Opnemen") {
      expect(container.textContent).not.toContain("Server URL");
      const open = [...container.querySelectorAll<HTMLButtonElement>("button")].find(b => b.textContent === "Systeeminstellingen openen")!;
      await act(async () => { open.click(); });
      expect(invoke).toHaveBeenCalledWith("open_microphone_settings");
      vi.mocked(invoke).mockRejectedValueOnce(new Error("unavailable"));
      await act(async () => { open.click(); });
      expect(container.querySelector('[role="alert"]')?.textContent).toContain("Privacy en beveiliging");
    }
  }
  await act(async () => { root.unmount(); });
  container.remove();
});


it.each([
  ["notulen", "Profielen en opmaak"],
  ["huisstijlen", "Profielen en opmaak"],
  ["obsidian", "Opslag en koppelingen"],
])("opens the new destination of the old %s link", async (tab, category) => {
  const container = document.body.appendChild(document.createElement("div"));
  const root = createRoot(container);
  await act(async () => root.render(<MemoryRouter initialEntries={[`/settings?tab=${tab}`]}><SettingsPage /></MemoryRouter>));
  expect(container.querySelector("[aria-current=page]")?.textContent).toBe(category);
  if (tab === "huisstijlen") expect(container.querySelector("[aria-pressed=true]")?.textContent).toBe("Huisstijlen");
  await act(async () => root.unmount());
  container.remove();
});

it("shows a mixed setup and returns from the setup dialog without changing it", async () => {
  const container = document.body.appendChild(document.createElement("div"));
  const root = createRoot(container);
  const oldSettings = { ...DEFAULT_SETTINGS, transcription_engine: "cloud_api", cloud_stt_provider: "openrouter",
    notulen_provider: "lm-studio" } as const;
  vi.mocked(loadCredential).mockResolvedValue("setup-test-key");
  useSettingsStore.setState(oldSettings);
  try {
    await act(async () => root.render(<MemoryRouter><SettingsPage /></MemoryRouter>));
    expect([...container.querySelectorAll("dd")].map(node => node.textContent)).toEqual(["Via OpenRouter", "Op deze pc"]);
    const trigger = [...container.querySelectorAll("button")].find(node => node.textContent === "Instelling wijzigen")!;
    trigger.focus();
    await act(async () => trigger.click());
    const dialog = container.querySelector("dialog")!;
    expect(dialog.open).toBe(true);
    await act(async () => dialog.dispatchEvent(new Event("cancel", { bubbles: true, cancelable: true })));
    expect(container.querySelector("dialog")).toBeNull();
    expect(document.activeElement).toBe(trigger);
    expect(useSettingsStore.getState()).toMatchObject(oldSettings);
  } finally {
    await act(async () => root.unmount());
    container.remove();
    vi.mocked(loadCredential).mockResolvedValue(null);
    useSettingsStore.setState(DEFAULT_SETTINGS);
  }
});
