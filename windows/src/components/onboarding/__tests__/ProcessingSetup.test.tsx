import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { ProcessingSetup } from "../ProcessingSetup";
import { useSettingsStore } from "../../../stores/settingsStore";
import { DEFAULT_SETTINGS } from "../../../types";

const { invoke } = vi.hoisted(() => ({ invoke: vi.fn() }));
vi.mock("@tauri-apps/api/core", () => ({ invoke }));
vi.mock("@tauri-apps/plugin-shell", () => ({ open: vi.fn() }));

let host: HTMLDivElement;
let root: Root;
let key: string | null;
let speechStatus: number;
let speechModels: string[];
let localSpeech: boolean;
let serverModels: string[];
let capabilities: string[];

beforeEach(() => {
  key = "stored-key";
  speechStatus = 200;
  speechModels = ["microsoft/mai-transcribe-2"];
  localSpeech = false;
  serverModels = [];
  capabilities = ["completion"];
  invoke.mockReset().mockImplementation(async (command, args) => {
    if (command === "load_credential") return key;
    if (command === "store_credential") { key = args.value; return; }
    if (command === "whisper_model_status") return { exists: localSpeech };
    if (command !== "proxy_request") throw new Error(command);
    if (args.request.url.startsWith("http://localhost:")) {
      if (args.request.url.endsWith("/api/show")) return { status: 200, body: JSON.stringify({ capabilities }) };
      const rows = serverModels.map(name => ({ name, id: name, ...(name === "llama3.2" ? { remote_host: "https://ollama.com" } : {}) }));
      return { status: 200, body: JSON.stringify({ data: rows, models: rows }) };
    }
    const speech = args.request.url.includes("output_modalities=transcription");
    const models = speech ? speechModels : ["anthropic/claude-sonnet-5.5"];
    return { status: speech ? speechStatus : 200, body: JSON.stringify({ data: models.map(id => ({ id })) }) };
  });
  useSettingsStore.setState({ ...DEFAULT_SETTINGS, notulen_provider: "openai", notulen_fallback_provider: "anthropic" });
  host = document.createElement("div");
  document.body.appendChild(host);
  root = createRoot(host);
});

afterEach(async () => { await act(async () => root.unmount()); host.remove(); });

const button = (text: string) => [...host.querySelectorAll("button")].find(node => node.textContent === text)!;
const click = (text: string) => act(async () => button(text).click());
async function begin(route = "online") {
  const onDone = vi.fn(), onClose = vi.fn();
  await act(async () => root.render(<ProcessingSetup firstRun onDone={onDone} onClose={onClose} />));
  await act(async () => host.querySelectorAll("input[type=radio]")[route === "online" ? 1 : 0].click());
  await click("Volgende");
  return { onDone, onClose };
}

it("checks both key-specific catalogs and only installs the pair on confirmation", async () => {
  const { onDone } = await begin();
  expect(host.textContent).toContain("Je audio gaat naar OpenRouter");
  expect(host.querySelector('input[type="password"]')).toBeNull();
  await click("Controleren");
  const requests = invoke.mock.calls.filter(([cmd]) => cmd === "proxy_request").map(([, args]) => args.request);
  expect(requests.map(request => request.url)).toEqual([
    "https://openrouter.ai/api/v1/models/user?output_modalities=transcription",
    "https://openrouter.ai/api/v1/models/user",
  ]);
  expect(requests.every(request => request.headers.Authorization === "Bearer stored-key")).toBe(true);
  expect(useSettingsStore.getState().notulen_provider).toBe("openai");
  await click("Instelling opslaan");
  expect(useSettingsStore.getState()).toMatchObject({
    transcription_engine: "cloud_api", cloud_stt_provider: "openrouter", cloud_stt_model: "microsoft/mai-transcribe-2",
    notulen_provider: "openrouter", openrouter_model: "anthropic/claude-sonnet-5.5", notulen_fallback_provider: "",
  });
  expect(onDone).toHaveBeenCalledOnce();
  expect(invoke.mock.calls.some(([cmd]) => cmd === "store_credential")).toBe(false);
});

it.each([
  [401, [], "weigert deze sleutel"], [503, [], "niet bereikbaar"], [200, [], "geen model voor het uitschrijven"],
] as const)("keeps existing settings on an incomplete catalog check (%d)", async (status, models, message) => {
  speechStatus = status;
  speechModels = [...models];
  const { onDone } = await begin();
  await click("Controleren");
  expect(host.querySelector("[role=alert]")?.textContent).toContain(message);
  expect(useSettingsStore.getState()).toMatchObject({
    transcription_engine: "whisper", notulen_provider: "openai", notulen_fallback_provider: "anthropic",
  });
  expect(onDone).not.toHaveBeenCalled();
  expect(key).toBe("stored-key");
});

it("requires a key or allows skipping without changing the existing choices", async () => {
  key = null;
  const { onClose } = await begin();
  await click("Controleren");
  expect(host.querySelector("[role=alert]")?.textContent).toContain("Vul je OpenRouter-sleutel in");
  await click("Terug");
  await click("Later instellen");
  expect(onClose).toHaveBeenCalledOnce();
  expect(useSettingsStore.getState().notulen_provider).toBe("openai");
});

it("checks the selected local speech model and a reachable local minutes model", async () => {
  localSpeech = true;
  serverModels = ["llama3.2:latest"];
  await begin("local");
  await click("Controleren");
  expect([...host.querySelectorAll("dd")].map(node => node.textContent)).toEqual(["Op deze pc", "Op deze pc"]);
  await click("Instelling opslaan");
  expect(useSettingsStore.getState()).toMatchObject({ transcription_engine: "whisper", notulen_provider: "ollama", notulen_fallback_provider: "" });
});


it("rejects an Ollama cloud alias advertised by a loopback service", async () => {
  localSpeech = true;
  serverModels = ["llama3.2"];
  await begin("local");
  await click("Controleren");
  expect(host.querySelector("[role=alert]")?.textContent).toContain("geen bereikbaar lokaal model");
  expect(useSettingsStore.getState().notulen_provider).toBe("openai");
});


it("rejects a local model that cannot generate text", async () => {
  localSpeech = true;
  serverModels = ["llama3.2:latest"];
  capabilities = ["embedding"];
  await begin("local");
  await click("Controleren");
  expect(host.querySelector("[role=alert]")?.textContent).toContain("geen bereikbaar lokaal model");
  expect(useSettingsStore.getState().notulen_provider).toBe("openai");
});

it("validates a replacement key without saving it until confirmation", async () => {
  await begin();
  await click("Andere sleutel gebruiken");
  const input = host.querySelector<HTMLInputElement>('input[type="password"]')!;
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(input, "replacement");
    input.dispatchEvent(new Event("input", { bubbles: true }));
  });
  await click("Controleren");
  expect(invoke.mock.calls.filter(([cmd]) => cmd === "proxy_request").map(([, args]) => args.request.headers.Authorization))
    .toEqual(["Bearer replacement", "Bearer replacement"]);
  expect(key).toBe("stored-key");
  await click("Instelling opslaan");
  expect(key).toBe("replacement");
  expect(useSettingsStore.getState().notulen_provider).toBe("openrouter");
});
