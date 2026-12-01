import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { isFinished, outcomeLabel, useTaskHistory } from "../taskHistory";
import { TaskDetailDialog } from "../../components/tasks/TaskDialogs";
import { deleteTaskRecording } from "../taskActions";
import { useRecordingStore } from "../../stores/recordingStore";
import type { TranscriptTask } from "../../types";

vi.mock("../tauriCommands", async (original) => ({ ...await original<typeof import("../tauriCommands")>(), deleteRecording: vi.fn().mockResolvedValue(undefined) }));

const task = (patch: Partial<TranscriptTask> = {}): TranscriptTask => ({
  task_id: "local-1", status: "completed", progress: 100, mode: "microphone", created_at: "2026-11-16T10:00:00.000Z",
  filename: "recording_1.wav", local_audio_path: "C:/rec/recording_1.wav", ...patch,
});

beforeEach(() => { localStorage.clear(); useTaskHistory.setState({ entries: [], pendingTitles: {} }); useRecordingStore.setState({ backgroundTasks: [] }); });
afterEach(() => vi.restoreAllMocks());

describe("task history review findings", () => {
  it("marks every entry that shares the deleted recording", async () => {
    useTaskHistory.getState().track(task());
    useTaskHistory.getState().track(task({ task_id: "local-2" }));
    await deleteTaskRecording(useTaskHistory.getState().entries.find(e => e.id === "local-1")!);
    expect(useTaskHistory.getState().entries.map(e => e.recording_deleted)).toEqual([true, true]);
  });

  it("keeps processing going when the stored history is invalid", async () => {
    localStorage.setItem("task-history", JSON.stringify({ state: { entries: null }, version: 0 }));
    await useTaskHistory.persist.rehydrate();
    expect(() => useTaskHistory.getState().track(task({ status: "transcribing" }))).not.toThrow();
    expect(useTaskHistory.getState().entries.map(e => e.id)).toEqual(["local-1"]);
    const keys = Array.from({ length: localStorage.length }, (_, i) => localStorage.key(i) ?? "");
    const aside = keys.find(key => key.startsWith("task-history.corrupt-"));
    expect(aside && localStorage.getItem(aside)).toContain('"entries":null');
  });

  it("keeps processing going when the history cannot be written", () => {
    const setItem = vi.spyOn(localStorage, "setItem").mockImplementation(() => { throw new DOMException("full", "QuotaExceededError"); });
    expect(() => useRecordingStore.getState().addBackgroundTask(task({ status: "transcribing" }))).not.toThrow();
    expect(setItem).toHaveBeenCalled();
    expect(useTaskHistory.getState().entries.map(e => e.id)).toEqual(["local-1"]);
  });

  it("repairs nested history data so the details never throw", async () => {
    const entry = { id: "local-1", title: "Overleg", created_at: "2026-11-16T10:00:00.000Z", status: "completed", transcript_id: "local-1",
      steps: [null, { label: "Transcriberen" }, { label: "Concept", started_at: "2026-11-16T10:00:00.000Z" }] };
    localStorage.setItem("task-history", JSON.stringify({ state: { entries: [entry, { id: 5 }] }, version: 0 }));
    await useTaskHistory.persist.rehydrate();
    const [loaded, ...rest] = useTaskHistory.getState().entries;
    expect(rest).toEqual([]);
    expect(loaded.steps.map(step => step.label)).toEqual(["Concept"]);
    const root = createRoot(document.createElement("div"));
    await act(async () => { root.render(<TaskDetailDialog entry={loaded} onAction={() => {}} onOpenNotule={() => {}} onClose={() => {}} />); });
    act(() => root.unmount());
  });

  it("marks runs cut off by a quit as interrupted and starts the next run clean", async () => {
    const stale = { id: "local-1", title: "Oude titel", title_edited: true, created_at: "2026-11-16T10:00:00.000Z", status: "transcribing",
      transcript_id: "local-1", steps: [{ label: "Transcriberen", started_at: "2026-11-16T10:00:00.000Z" }] };
    const old = { ...stale, id: "srv-1", transcript_id: "srv-1", title_edited: false };
    localStorage.setItem("task-history", JSON.stringify({ state: { entries: [stale, old] }, version: 0 }));
    await useTaskHistory.persist.rehydrate();
    const [local, older] = useTaskHistory.getState().entries;
    expect(isFinished(local.status)).toBe(true);
    expect(outcomeLabel(local, false)).toBe("Onderbroken");
    expect(outcomeLabel(older, false)).toBe("Onderbroken");  // an old server run can no longer finish

    useTaskHistory.getState().track(task({ status: "transcribing", extracted_title: "Nieuwe titel" }));
    const rerun = useTaskHistory.getState().entries[0];
    expect(rerun.title_edited).toBe(false);
    expect(rerun.title).toBe("Nieuwe titel");
    expect(rerun.steps).toHaveLength(1);
    expect(rerun.error_message).toBeUndefined();
  });
});
