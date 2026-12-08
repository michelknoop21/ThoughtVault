import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

type Request = { url: string; headers?: Record<string, string> };
const { invoke } = vi.hoisted(() => ({ invoke: vi.fn() }));
vi.mock("@tauri-apps/api/core", () => ({ invoke }));

import { NotulenStep } from "../../onboarding/NotulenStep";
import { CappedModelSelect } from "../CappedModelSelect";
import { CloudSttSettings } from "../CloudSttSettings";
import { deleteCredential, storeCredential } from "../../../services/tauriCommands";
import { useSettingsStore } from "../../../stores/settingsStore";
import { DEFAULT_SETTINGS } from "../../../types";

vi.mock("@tauri-apps/plugin-shell", () => ({ open: vi.fn() }));

/** The real credential functions run against this store, so saving a key takes the same path as in the app. */
const keys = new Map<string, string>();
let requests: Request[] = [];
const cheap = { prompt: "0.000001", completion: "0.000002" };
const bodies: [string, unknown[]][] = [
  ["/models/user?output_modalities=transcription", [{ id: "vendor/new-stt" }]],
  ["/models/user", [{ id: "vendor/new-model", pricing: cheap }, { id: "vendor/too-expensive", pricing: { prompt: "0.00001", completion: "0.00005" } }]],
  ["api.openai.com/v1/models", [{ id: "gpt-6-luna" }, { id: "gpt-6-luna-audio" }, { id: "gpt-unknown-price" }, { id: "text-embedding-3" }]],
  ["api.anthropic.com/v1/models", [{ id: "claude-sonnet-4-6" }, { id: "claude-opus-5-5" }]],
];

let host: HTMLDivElement;
let root: Root;
const options = () => [...host.querySelectorAll("option")].map(option => option.value);
const flush = () => act(async () => { await vi.advanceTimersByTimeAsync(0); });
const type = (value: string) => act(async () => {
  const input = host.querySelector<HTMLInputElement>("#onb-key-input")!;
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(input, value);
  input.dispatchEvent(new Event("input", { bubbles: true }));
});

beforeEach(() => {
  vi.useFakeTimers();
  keys.clear();
  requests = [];
  invoke.mockReset().mockImplementation(async (command: string, args: { key: string; value: string; request: Request }) => {
    if (command === "load_credential") return keys.get(args.key) ?? null;
    if (command === "store_credential") { keys.set(args.key, args.value); return undefined; }
    if (command === "delete_credential") { keys.delete(args.key); return undefined; }
    requests.push(args.request);
    const match = bodies.find(([part]) => args.request.url.includes(part));
    return { status: 200, body: JSON.stringify({ data: match?.[1] ?? [] }) };
  });
  useSettingsStore.setState({ ...DEFAULT_SETTINGS });
  host = document.createElement("div");
  document.body.appendChild(host);
  root = createRoot(host);
});

afterEach(async () => {
  await act(async () => root.unmount());
  host.remove();
  vi.useRealTimers();
});

it("loads the models of a key saved while the list is open and drops them when it is removed", async () => {
  await act(async () => root.render(<CappedModelSelect provider="openrouter" label="Model" value={DEFAULT_SETTINGS.openrouter_model} onChange={vi.fn()} />));
  await flush();
  expect(requests).toEqual([]);
  expect(options()).not.toContain("vendor/new-model");

  await act(async () => { await storeCredential("openrouter_api_key", "sk-or-new"); });
  await flush();
  expect(options()).toContain("vendor/new-model");
  expect(options()).not.toContain("vendor/too-expensive");

  requests = [];
  await act(async () => { await storeCredential("openai_api_key", "sk-other"); });
  await flush();
  expect(requests).toEqual([]); // another provider's key changes nothing here

  await act(async () => { await deleteCredential("openrouter_api_key"); });
  await flush();
  expect(options()).not.toContain("vendor/new-model");
});

it("loads the transcription models of a key saved while the settings are open", async () => {
  useSettingsStore.setState({ cloud_stt_provider: "openrouter", cloud_stt_model: "openai/whisper-large-v3" });
  await act(async () => root.render(<CloudSttSettings />));
  await flush();
  expect(options()).not.toContain("vendor/new-stt");
  await act(async () => { await storeCredential("openrouter_api_key", "sk-or-new"); });
  await flush();
  expect(options()).toContain("vendor/new-stt");
});

it.each([
  ["openai", "Bearer sk-test", ["gpt-6-luna"], ["gpt-6-luna-audio", "gpt-unknown-price", "text-embedding-3"]],
  ["anthropic", undefined, ["claude-sonnet-4-6"], ["claude-opus-5-5"]],
] as const)("loads the %s models the key may use, within the price cap", async (provider, authorization, shown, hidden) => {
  keys.set(`${provider}_api_key`, "sk-test");
  await act(async () => root.render(<CappedModelSelect provider={provider} label="Model" value="" onChange={vi.fn()} />));
  await flush();
  expect(requests).toHaveLength(1);
  expect(requests[0].headers?.Authorization).toBe(authorization);
  if (provider === "anthropic") expect(requests[0].headers).toMatchObject({ "x-api-key": "sk-test", "anthropic-version": "2023-06-01" });
  for (const model of shown) expect(options()).toContain(model);
  for (const model of hidden) expect(options()).not.toContain(model);
});

it("shows the models of a pasted wizard key without saving it, and never sends it to another provider", async () => {
  await act(async () => root.render(<NotulenStep onBack={vi.fn()} onDone={vi.fn()} />));
  await flush();
  await type("sk-or-pasted");
  expect(requests).toEqual([]); // waits for a pause in typing
  await act(async () => { await vi.advanceTimersByTimeAsync(1000); });
  expect(requests.map(request => request.headers?.Authorization)).toEqual(["Bearer sk-or-pasted"]);
  expect(options()).toContain("vendor/new-model");
  expect(keys.size).toBe(0);

  requests = [];
  await type("sk-or-second");
  const other = [...host.querySelectorAll("button")].find(button => button.textContent?.startsWith("Andere aanbieder"))!;
  await act(async () => other.click());
  await act(async () => { await vi.advanceTimersByTimeAsync(2000); });
  expect(requests).toEqual([]);
  expect(options()).not.toContain("vendor/new-model");
});
