import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vitest";
import { SavedRecordings, readableName } from "../SavedRecordings";
import { useTaskHistory } from "../../../services/taskHistory";

const mocks = vi.hoisted(() => ({
  confirm: vi.fn(), delete: vi.fn(async () => {}), cleanup: vi.fn(async () => 1),
}));
vi.mock("../../ui/useConfirmation", () => ({ useConfirmation: () => ({ confirm: mocks.confirm, confirmation: null }) }));
vi.mock("../../ui/InfoBar", () => ({ useToast: () => ({ show: vi.fn() }) }));
vi.mock("../../../stores/settingsStore", () => ({ useSettingsStore: () => ({ processing_mode: "local" }) }));
vi.mock("../../../services/localPipeline", () => ({ processLocally: vi.fn() }));
vi.mock("../../../services/uploadAndTrack", () => ({ uploadAndTrack: vi.fn() }));
vi.mock("../../../services/tauriCommands", () => ({
  getRecordingsDir: vi.fn(async () => "recordings"),
  listRecordings: vi.fn(async () => [{ path: "recordings/qa.wav", filename: "qa.wav", created_at: 1, size_bytes: 100, duration_seconds: 1 }]),
  deleteRecording: mocks.delete, cleanupOldRecordings: mocks.cleanup,
}));

it("requires explicit confirmation before deleting one recording or cleaning old recordings", async () => {
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(<SavedRecordings initiallyExpanded />));
  mocks.confirm.mockResolvedValue(false);
  await act(async () => (container.querySelector('[title="Verwijderen"]') as HTMLElement).click());
  await act(async () => (container.querySelector('[title="Opnames ouder dan 30 dagen verwijderen"]') as HTMLElement).click());
  expect(mocks.delete).not.toHaveBeenCalled();
  expect(mocks.cleanup).not.toHaveBeenCalled();
  mocks.confirm.mockResolvedValue(true);
  await act(async () => (container.querySelector('[title="Verwijderen"]') as HTMLElement).click());
  expect(mocks.delete).toHaveBeenCalledWith("recordings/qa.wav");
  await act(async () => (container.querySelector('[title="Opnames ouder dan 30 dagen verwijderen"]') as HTMLElement).click());
  expect(mocks.cleanup).toHaveBeenCalledWith("recordings", 30);
  await act(async () => root.unmount());
});

it("offers both row actions in the narrow-window menu", async () => {
  const { processLocally } = await import("../../../services/localPipeline");
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(<SavedRecordings initiallyExpanded />));
  const item = (label: string) => [...container.querySelectorAll(".saved-more-menu button")].find(b => b.textContent === label) as HTMLElement;
  const more = () => container.querySelector('[title="Meer opties"]') as HTMLElement;
  expect(container.querySelector(".saved-more-menu")).toBeNull();
  await act(async () => more().click());
  expect(more().getAttribute("aria-expanded")).toBe("true");
  await act(async () => item("Opnieuw verwerken").click());
  expect(vi.mocked(processLocally).mock.calls[0][0]).toBe("recordings/qa.wav");
  expect(container.querySelector(".saved-more-menu")).toBeNull();
  mocks.delete.mockClear();
  mocks.confirm.mockResolvedValue(true);
  await act(async () => more().click());
  await act(async () => item("Verwijderen").click());
  expect(mocks.delete).toHaveBeenCalledWith("recordings/qa.wav");
  await act(async () => root.unmount());
});

it("shows every recording with its note title and filters on search", async () => {
  const { listRecordings } = await import("../../../services/tauriCommands");
  const files = Array.from({ length: 25 }, (_, i) => ({
    path: `recordings/combined_${i}.wav`, filename: `combined_${i}.wav`, created_at: 1_794_000_000 + i, size_bytes: 100, duration_seconds: 60,
  }));
  vi.mocked(listRecordings).mockResolvedValueOnce(files);
  useTaskHistory.setState({ entries: [{ id: "t1", title: "AI inzetten voor offertes", created_at: "", status: "completed",
    audio_path: "C:\\Users\\x\\Recordings\\combined_3.wav", transcript_id: "n1", steps: [] }] });
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(<SavedRecordings initiallyExpanded />));
  expect(container.querySelectorAll('[title="Opnieuw verwerken"]')).toHaveLength(25);
  expect(container.textContent).toContain("AI inzetten voor offertes");
  const input = container.querySelector('input[aria-label="Zoek opnames"]') as HTMLInputElement;
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(input, "offertes");
    input.dispatchEvent(new Event("input", { bubbles: true }));
  });
  expect(container.querySelectorAll('[title="Opnieuw verwerken"]')).toHaveLength(1);
  expect(container.textContent).toContain("1 van 25");
  await act(async () => root.unmount());
});

it("turns file names into readable names", () => {
  expect(readableName("import_1794926517_bron-3.wav")).toBe("bron-3");
  expect(readableName("combined_1796723191.wav")).toBe("Opname (microfoon en systeemgeluid)");
});
