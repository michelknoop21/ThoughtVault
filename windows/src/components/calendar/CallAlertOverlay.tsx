import { useEffect, useState } from "react";
import { useNavigate } from "react-router-dom";
import {
  VideoChat24Regular,
  MicRecord24Regular,
  Dismiss24Regular,
  Calendar24Regular,
} from "../ui/StudioIcons";
import { useCalendarStore } from "../../stores/calendarStore";
import { useRecordingStore } from "../../stores/recordingStore";
import { MicrosoftGraphService } from "../../services/microsoftGraph";
import { sendMeetingNotification } from "../../services/meetingNotifications";
import { stopRecording } from "../../services/tauriCommands";
import type { CalendarEvent } from "../../types";
import { formatCountdown, scheduledStartOutcome } from "./scheduledStart";

/** A recording waiting for the meeting start, or blocked because another one was running. */
interface ScheduledRecording {
  event: CalendarEvent;
  phase: "scheduled" | "blocked";
}

/** Resolves once the recorder is idle again, or after the timeout. */
function waitForIdle(timeoutMs = 60_000): Promise<boolean> {
  return new Promise((resolve) => {
    if (useRecordingStore.getState().phase === "idle") return resolve(true);
    const timer = setTimeout(() => { unsubscribe(); resolve(false); }, timeoutMs);
    const unsubscribe = useRecordingStore.subscribe((state) => {
      if (state.phase !== "idle") return;
      clearTimeout(timer);
      unsubscribe();
      resolve(true);
    });
  });
}

const ALERT_LOOKAHEAD_MS = 5 * 60 * 1000; // 5 minutes before meeting
const CHECK_INTERVAL_MS  = 60 * 1000;      // check every minute

export function CallAlertOverlay() {
  const navigate = useNavigate();
  const calendar = useCalendarStore();
  const { setMode, setAutoStart, setPendingSeedAttendees } = useRecordingStore();
  const [upcomingAlert, setUpcomingAlert] = useState<CalendarEvent | null>(null);
  const [dismissed, setDismissed] = useState<Set<string>>(new Set());
  const [scheduled, setScheduled] = useState<ScheduledRecording | null>(null);
  const [now, setNow] = useState(Date.now());

  // Timer for a scheduled start, plus a one-second tick for the countdown.
  useEffect(() => {
    if (scheduled?.phase !== "scheduled") return;
    const startMs = new Date(scheduled.event.start).getTime();
    const tick = setInterval(() => setNow(Date.now()), 1000);
    const timer = setTimeout(() => {
      const busy = useRecordingStore.getState().phase !== "idle";
      const outcome = scheduledStartOutcome(startMs, Date.now(), busy);
      if (outcome === "blocked") {
        setScheduled({ event: scheduled.event, phase: "blocked" });
        return;
      }
      setScheduled(null);
      if (outcome === "start") handleRecord(scheduled.event);
      else handleDismiss(scheduled.event);
    }, Math.max(0, startMs - Date.now()));
    return () => { clearInterval(tick); clearTimeout(timer); };
  }, [scheduled]);

  useEffect(() => {
    if (!calendar.isConnected) return;

    // Initial load
    MicrosoftGraphService.getUpcomingEvents();

    const interval = setInterval(() => {
      MicrosoftGraphService.getUpcomingEvents();
      checkForUpcoming();
    }, CHECK_INTERVAL_MS);

    checkForUpcoming();
    return () => clearInterval(interval);
  }, [calendar.isConnected]);

  useEffect(() => {
    checkForUpcoming();
  }, [calendar.events]);

  function checkForUpcoming() {
    const now = Date.now();
    const upcoming = calendar.events.find((event) => {
      if (dismissed.has(event.id)) return false;
      const start = new Date(event.start).getTime();
      const msBefore = start - now;
      return msBefore > 0 && msBefore <= ALERT_LOOKAHEAD_MS;
    });

    setUpcomingAlert(upcoming || null);
    // Send OS notification for the detected meeting
    if (upcoming) {
      sendMeetingNotification(upcoming);
    }
  }

  function handleDismiss(event = scheduled?.event ?? upcomingAlert) {
    if (event) {
      setDismissed((prev) => new Set([...prev, event.id]));
    }
    setScheduled(null);
    setUpcomingAlert(null);
  }

  function handleSchedule(event: CalendarEvent) {
    setNow(Date.now());
    setScheduled({ event, phase: "scheduled" });
  }

  async function handleStopAndStartNew(event: CalendarEvent) {
    try {
      await stopRecording();
    } catch (e) {
      console.error("[CallAlert] Stop failed:", e);
      return;
    }
    // Processing of the stopped recording continues; only wait until the recorder is free.
    if (await waitForIdle()) handleRecord(event);
  }

  // Recordings started from the meeting alert always capture mic and system audio.
  function handleRecord(event: CalendarEvent) {
    setMode("combined");
    setAutoStart(true);
    // Store attendee emails so SeedReviewSheet can filter new people on stop (D-07/D-10)
    setPendingSeedAttendees(event.attendees?.filter(Boolean) ?? []);
    useRecordingStore.setState({ activeMeeting: event, recordingTitleMode: "meeting" });
    // Signal that main window should minimize after recording starts
    useRecordingStore.getState().setMinimizeOnAutoStart(true);
    handleDismiss(event);
    navigate("/recording");
  }

  const alert = scheduled?.event ?? upcomingAlert;
  if (!alert) return null;

  const startMs = new Date(alert.start).getTime();
  const startTime = new Date(alert.start).toLocaleTimeString("nl-NL", {
    hour: "2-digit",
    minute: "2-digit",
  });

  const isVideoCall = !!alert.join_url;
  const statusLine = scheduled?.phase === "scheduled"
    ? `Opname start over ${formatCountdown(startMs, now)}`
    : scheduled?.phase === "blocked"
      ? "Niet gestart: er loopt al een opname"
      : `Begint om ${startTime}${alert.platform ? ` · ${alert.platform}` : ""}`;

  return (
    <div
      className="fixed bottom-6 right-6 z-50 animate-reveal-up"
      style={{ width: 400, maxWidth: "calc(100vw - 48px)" }}
    >
      <div
        className="card-elevated rounded-xl overflow-hidden"
        style={{ border: "1px solid var(--stroke-card)" }}
      >
        {/* Brand bar top */}
        <div className="brand-bar" />

        <div className="p-4">
          <div className="flex items-start justify-between gap-3">
            <div className="flex items-center gap-3">
              <div
                className="w-10 h-10 rounded-lg flex items-center justify-center flex-shrink-0"
                style={{
                  background: isVideoCall
                    ? "rgba(144, 72, 240, 0.10)"
                    : "rgba(0, 120, 212, 0.10)",
                }}
              >
                {isVideoCall
                  ? <VideoChat24Regular style={{ color: "#9048F0", fontSize: 20 }} />
                  : <Calendar24Regular style={{ color: "#0078D4", fontSize: 20 }} />
                }
              </div>
              <div className="min-w-0">
                <p
                  className="text-sm font-semibold truncate"
                  style={{ color: "var(--text-primary)" }}
                >
                  {alert.title}
                </p>
                <p className="text-xs" style={{ color: "var(--text-tertiary)", fontVariantNumeric: "tabular-nums" }}>
                  {statusLine}
                </p>
              </div>
            </div>
            <button
              onClick={() => handleDismiss()}
              className="flex-shrink-0 w-7 h-7 flex items-center justify-center rounded-md transition-colors"
              style={{ color: "var(--text-tertiary)" }}
              title="Sluiten"
            >
              <Dismiss24Regular style={{ fontSize: 16 }} />
            </button>
          </div>

          <div className="flex flex-wrap gap-2 mt-3">
            {scheduled?.phase === "scheduled" ? (
              <>
                <button onClick={() => handleDismiss()} className="btn btn-ghost text-xs px-3 whitespace-nowrap">
                  Annuleren
                </button>
                <button onClick={() => handleRecord(alert)} className="btn btn-accent flex-1 text-xs whitespace-nowrap">
                  <MicRecord24Regular style={{ fontSize: 14 }} />
                  Nu starten
                </button>
              </>
            ) : scheduled?.phase === "blocked" ? (
              <>
                <button onClick={() => handleDismiss()} className="btn btn-ghost text-xs px-3 whitespace-nowrap">
                  Negeren
                </button>
                <button onClick={() => void handleStopAndStartNew(alert)} className="btn btn-accent flex-1 text-xs whitespace-nowrap">
                  <MicRecord24Regular style={{ fontSize: 14 }} />
                  Stop en start nieuwe
                </button>
              </>
            ) : (
              <>
                <button onClick={() => handleDismiss()} className="btn btn-ghost text-xs px-3 whitespace-nowrap">
                  Negeren
                </button>
                {startMs > Date.now() && (
                  <button onClick={() => handleSchedule(alert)} className="btn btn-ghost text-xs px-3 whitespace-nowrap">
                    Start om {startTime}
                  </button>
                )}
                <button onClick={() => handleRecord(alert)} className="btn btn-accent flex-1 text-xs whitespace-nowrap">
                  <MicRecord24Regular style={{ fontSize: 14 }} />
                  Start nu
                </button>
              </>
            )}
          </div>
        </div>
      </div>
    </div>
  );
}
