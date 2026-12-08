/** A start missed by more than this (PC asleep) is dropped instead of started late. */
export const LATE_TOLERANCE_MS = 60 * 1000;

export type ScheduledOutcome = "start" | "missed" | "blocked";

/** Decides what happens when the timer of a scheduled recording ends. */
export function scheduledStartOutcome(startMs: number, nowMs: number, recorderBusy: boolean): ScheduledOutcome {
  if (nowMs - startMs > LATE_TOLERANCE_MS) return "missed";
  return recorderBusy ? "blocked" : "start";
}

/** "3:07" until the meeting starts; never negative. */
export function formatCountdown(startMs: number, nowMs: number): string {
  const seconds = Math.max(0, Math.ceil((startMs - nowMs) / 1000));
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`;
}
