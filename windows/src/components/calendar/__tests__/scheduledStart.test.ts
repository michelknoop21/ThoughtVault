import { expect, it } from "vitest";
import { formatCountdown, LATE_TOLERANCE_MS, scheduledStartOutcome } from "../scheduledStart";

const start = Date.UTC(2026, 11, 8, 10, 0);

it("starts at the meeting start", () => {
  expect(scheduledStartOutcome(start, start, false)).toBe("start");
});

it("still starts within the late tolerance", () => {
  expect(scheduledStartOutcome(start, start + LATE_TOLERANCE_MS, false)).toBe("start");
});

it("drops a start missed by more than a minute", () => {
  expect(scheduledStartOutcome(start, start + LATE_TOLERANCE_MS + 1, false)).toBe("missed");
});

it("is blocked while another recording runs", () => {
  expect(scheduledStartOutcome(start, start, true)).toBe("blocked");
});

it("formats the countdown and never goes negative", () => {
  expect(formatCountdown(start, start - 187_000)).toBe("3:07");
  expect(formatCountdown(start, start + 5_000)).toBe("0:00");
});
