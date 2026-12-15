import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { beforeEach, afterEach, expect, it, vi } from "vitest";
import { VoysMonitor } from "../Voys";
import { useRecordingStore } from "../../stores/recordingStore";
import { useSettingsStore } from "../../stores/settingsStore";
import { startRecording, pauseRecording, resumeRecording, stopRecording } from "../../services/tauriCommands";

let state = "active:call";
vi.mock("@tauri-apps/api/core", () => ({
  invoke: async (name: string) => name === "voys_status" ? [["chrome", state]] : [["Chrome"], []],
}));
vi.mock("@tauri-apps/api/window", () => ({ getCurrentWindow: () => ({ show: async () => {}, setFocus: async () => {} }) }));
vi.mock("../../services/mainRecordingLifetime", () => ({ requireMainRecordingHandler: async () => () => true }));
vi.mock("../../hooks/useWidgetWindow", () => ({ openWidgetWindow: async () => {} }));
vi.mock("../../services/tauriCommands", () => ({
  getAudioDevices: async () => [], getRecordingsDir: async () => "dir",
  startRecording: vi.fn(async () => "call.wav"),
  pauseRecording: vi.fn(async () => useRecordingStore.setState({ phase: "paused" })),
  resumeRecording: vi.fn(async () => useRecordingStore.setState({ phase: "recording" })),
  stopRecording: vi.fn(async () => useRecordingStore.getState().reset()),
}));

let root: Root;
const host = document.createElement("div");
const button = (label: string) => [...host.querySelectorAll("button")].find(b => b.textContent === label)!;
async function tick(next: string) {
  state = next;
  await act(async () => { await vi.advanceTimersByTimeAsync(160); });
}
beforeEach(async () => {
  vi.useFakeTimers();
  vi.clearAllMocks();
  state = "active:call";
  useSettingsStore.setState({ voys_enabled: true });
  useRecordingStore.getState().reset();
  useRecordingStore.setState({ selectedProfileId: "previous", mode: "microphone" });
  root = createRoot(host);
  await act(async () => root.render(<VoysMonitor />));
});
afterEach(async () => {
  await act(async () => root.unmount());
  vi.useRealTimers();
});

it("ignores the entire call and leaves other recordings alone", async () => {
  await act(async () => button("Negeren").click());
  await tick("hold:call");
  await tick("active:call");
  expect(host.querySelector("dialog")).toBeNull();
  expect(startRecording).not.toHaveBeenCalled();
  await act(async () => useRecordingStore.setState({ phase: "recording", filePath: "manual.wav" }));
  await tick("idle");
  expect(stopRecording).not.toHaveBeenCalled();
});

it("records only on consent, pauses, resumes and stops on hangup", async () => {
  expect(startRecording).not.toHaveBeenCalled();
  await act(async () => button("Opnemen").click());
  expect(startRecording).toHaveBeenCalledWith(null, "combined", "dir", "call");
  expect(useRecordingStore.getState().selectedProfileId).toBe("klantgesprek");
  await tick("hold:call");
  expect(pauseRecording).toHaveBeenCalledOnce();
  await tick("active:call");
  expect(resumeRecording).toHaveBeenCalledOnce();
  await tick("idle");
  await tick("idle");
  expect(stopRecording).toHaveBeenCalledOnce();
  expect(useRecordingStore.getState().selectedProfileId).toBe("previous");
});

it("rejects a stale prompt", async () => {
  state = "idle";
  await act(async () => button("Opnemen").click());
  expect(startRecording).not.toHaveBeenCalled();
});
