import { useState, useEffect, useRef, type CSSProperties } from "react";
import { useNavigate } from "react-router-dom";
import { open } from "@tauri-apps/plugin-dialog";
import {
  MicRecord24Regular,
  Stop24Regular,
  Pause24Regular,
  Play24Regular,
  Edit24Regular,
  ArrowUpload24Regular,
  VideoChat24Regular,
  People24Regular,
  Person24Regular,
  Tag24Regular,
  WaveformIcon,
} from "../components/ui/StudioIcons";
import { useRecordingStore } from "../stores/recordingStore";
import { requireMainRecordingHandler } from "../services/mainRecordingLifetime";
import { reportFailure } from "../services/crashReporter";
import { useSettingsStore } from "../stores/settingsStore";
import { useTranscriptsStore } from "../stores/transcriptsStore";
import { useProfilesStore } from "../stores/profilesStore";
import { useAudioLevelsRef, useAudioLevel, useAudioBandsRef } from "../hooks/useAudioLevel";
import { openWidgetWindow, closeWidgetWindow } from "../hooks/useWidgetWindow";
import {
  shouldReportRecordingFailure,
  recordingErrorForUI,
  startRecording,
  stopRecording,
  pauseRecording,
  resumeRecording,
  importAudio,
} from "../services/tauriCommands";
import { processLocally } from "../services/localPipeline";
import { uploadAndTrack } from "../services/uploadAndTrack";
import { api } from "../services/api";
import { createSSEClient } from "../services/sse";
import { WaveformVisualizer } from "../components/recording/WaveformVisualizer";
import { SavedRecordings } from "../components/recording/SavedRecordings";
import { SeedReviewSheet } from "./SeedReviewSheet";
import { ParticipantPicker } from "./ParticipantPicker";
import { usePeopleDirectoryStore } from "../stores/peopleDirectoryStore";
import { RecordingNotebook } from "../components/recording/RecordingNotebook";
import { saveQuickNote } from "../services/quickNotes";
import { useCalendarStore } from "../stores/calendarStore";

import { DocumentText24Regular } from "../components/ui/StudioIcons";

import { studioLayout } from "../components/recording/studioLayout";

import { useConfirmation } from "../components/ui/useConfirmation";

export function RecordingPage() {
  const { confirm, confirmation } = useConfirmation();
  const workspaceRef = useRef<HTMLElement>(null);
  const [workspaceSize, setWorkspaceSize] = useState({ width: 0, height: 0 });
  useEffect(() => {
    const element = workspaceRef.current;
    if (!element) return;
    const observer = new ResizeObserver(([entry]) => {
      const { width, height } = entry.contentRect;
      setWorkspaceSize({ width, height });
    });
    observer.observe(element);
    return () => observer.disconnect();
  }, []);
  const geometry = studioLayout(workspaceSize.width, workspaceSize.height);
  const workspaceStyle = Object.fromEntries(Object.entries(geometry).map(([key, value]) =>
    [`--${key.replace(/[A-Z]/g, letter => `-${letter.toLowerCase()}`)}`, `${value}px`])) as CSSProperties;
  const navigate = useNavigate();
  const mode = useRecordingStore((s) => s.mode);
  const phase = useRecordingStore((s) => s.phase);
  const autoStart = useRecordingStore((s) => s.autoStart);
  const setMode = useRecordingStore((s) => s.setMode);
  const setPhase = useRecordingStore((s) => s.setPhase);
  const setFilePath = useRecordingStore((s) => s.setFilePath);
  const setAutoStart = useRecordingStore((s) => s.setAutoStart);
  const startTimer = useRecordingStore((s) => s.startTimer);
  const addBackgroundTask = useRecordingStore((s) => s.addBackgroundTask);
  const updateBackgroundTask = useRecordingStore((s) => s.updateBackgroundTask);
  const removeBackgroundTask = useRecordingStore((s) => s.removeBackgroundTask);
  const setSelectedProfileId = useRecordingStore((s) => s.setSelectedProfileId);
  const usePremium = useRecordingStore((s) => s.usePremium);
  const setUsePremium = useRecordingStore((s) => s.setUsePremium);

  const settings = useSettingsStore();
  const { addTranscript } = useTranscriptsStore();
  const profiles = useProfilesStore((s) => s.profiles);

  const isYouTubeEnabled = useRecordingStore((s) => s.isYouTubeEnabled);
  const youtubeURL = useRecordingStore((s) => s.youtubeURL);
  const isSubmittingYouTube = useRecordingStore((s) => s.isSubmittingYouTube);
  const youtubeError = useRecordingStore((s) => s.youtubeError);
  const setYouTubeEnabled = useRecordingStore((s) => s.setYouTubeEnabled);
  const setYouTubeURL = useRecordingStore((s) => s.setYouTubeURL);
  const setSubmittingYouTube = useRecordingStore((s) => s.setSubmittingYouTube);
  const setYouTubeError = useRecordingStore((s) => s.setYouTubeError);
  const youtubeProfileId = useRecordingStore((s) => s.youtubeProfileId);
  const setYouTubeProfileId = useRecordingStore((s) => s.setYouTubeProfileId);

  // Profile selection is stored globally so the global recording handler can access it
  const selectedProfileId = useRecordingStore((s) => s.selectedProfileId);
  const [error, setError] = useState<string | null>(null);
  const [isImporting, setIsImporting] = useState(false);
  const [seedCandidates, setSeedCandidates] = useState<string[]>([]);

  const identityTitle = useRecordingStore(s => s.recordingTitle);
  const identityMode = useRecordingStore(s => s.recordingTitleMode);
  const identityMeeting = useRecordingStore(s => s.activeMeeting);
  const calendarEvents = useCalendarStore(s => s.events);
  const currentMeeting = identityMeeting ?? calendarEvents.find(event => new Date(event.start).getTime() <= Date.now() && new Date(event.end).getTime() > Date.now());
  const calendarAccountEmail = useCalendarStore((s) => s.accountEmail);
  const newSeedCandidates = usePeopleDirectoryStore((s) => s.newSeedCandidates);

  const audioLevelsRef = useAudioLevelsRef();
  const audioBandsRef = useAudioBandsRef();
  const filePathRef = useRef<string>("");

  // A persisted legacy profile ID is still valid for old documents, but not
  // for a new recording. Choose the current default when options change.
  useEffect(() => {
    if (profiles.length === 0 || profiles.some((profile) => profile.id === selectedProfileId)) return;
    const fallback = profiles.find((profile) => profile.id === settings.default_profile_id) ?? profiles[0];
    setSelectedProfileId(fallback.id);
  }, [profiles, selectedProfileId, settings.default_profile_id, setSelectedProfileId]);

  useEffect(() => {
    if (autoStart && phase === "idle") {
      setAutoStart(false);
      handleStartRecording();
    }
    // Also when the page is already open: navigating to it then does not remount it.
  }, [autoStart, phase]);

  // Check feature flags on mount
  useEffect(() => {
    if (settings.processing_mode === "local") {
      setYouTubeEnabled(false);
      return;
    }
    api.fetchFeatures()
      .then((features) => setYouTubeEnabled(features.youtube_transcription ?? false))
      .catch(() => setYouTubeEnabled(false));
  }, [settings.processing_mode]);

  // Initialize YouTube profile ID from default when profiles load
  useEffect(() => {
    if (profiles.length > 0 && !youtubeProfileId) {
      setYouTubeProfileId(settings.default_profile_id || profiles[0].id);
    }
  }, [profiles]);

  // NOTE: recording-stopped and recording-error event listeners are handled globally
  // in useGlobalRecordingHandler (mounted in ProtectedRoutes) so they survive page navigation.
  // This ensures uploads trigger even when the user stops from the floating widget
  // while on a different page.

  async function handleSubmitYouTube() {
    const url = youtubeURL.trim();
    if (!url) return;

    const ytPattern = /^https?:\/\/(www\.)?(youtube\.com\/(watch\?v=|shorts\/|live\/)|youtu\.be\/)/;
    if (!ytPattern.test(url)) {
      setYouTubeError("Ongeldige YouTube URL");
      return;
    }

    setSubmittingYouTube(true);
    setYouTubeError(null);

    try {
      const task = await api.transcribeYouTube(url, youtubeProfileId || selectedProfileId);

      // Add as background task and track via SSE
      addBackgroundTask(task);
      setYouTubeURL("");

      const sseClient = createSSEClient(api.getStreamUrl(task.task_id));
      sseClient.connect(
        (update) => updateBackgroundTask(task.task_id, update),
        (err) => {
          console.error("[SSE] YouTube task error:", err);
          updateBackgroundTask(task.task_id, { status: "failed", error_message: "Verbinding verloren" });
        },
        async (status) => {
          if (status === "failed" || status === "cancelled" || status === "error") return;
          try {
            const transcripts = await api.getTranscripts();
            const result = transcripts.find(item => item.task_id === task.task_id || item.id === task.task_id);
            if (!result) throw new Error("Het resultaat is nog niet beschikbaar. Vernieuw Opnames.");
            addTranscript(result);
            removeBackgroundTask(task.task_id);
          } catch (err) {
            updateBackgroundTask(task.task_id, { status: "failed", error_message: err instanceof Error ? err.message : String(err) });
          }
        }
      );
    } catch (err) {
      const msg = err instanceof Error ? err.message : "YouTube transcriptie mislukt";
      setYouTubeError(msg);
      void reportFailure("transcriberen", "YouTube transcriptie mislukt", "youtube_submit_failed");
    } finally {
      setSubmittingYouTube(false);
    }
  }

  async function handleStartRecording(recordingMode = mode) {
    setMode(recordingMode);
    setPhase("preparing");
    setError(null);

    try {
      const recordingCurrent = await requireMainRecordingHandler();
      const outputDir = await getRecordingsDir();
      if (!recordingCurrent()) throw new Error("Recording handler changed");
      const filePath = await startRecording(null, recordingMode, outputDir);
      filePathRef.current = filePath;
      setFilePath(filePath);
      setPhase("recording");
      audioLevelsRef.current = [];
      startTimer();
      openWidgetWindow().catch((e) => console.error("[Recording] Widget open failed:", e));
      // Minimize main window if recording was auto-started from calendar alert
      if (useRecordingStore.getState().minimizeOnAutoStart) {
        useRecordingStore.getState().setMinimizeOnAutoStart(false);
        import("@tauri-apps/api/window").then(({ getCurrentWindow }) => {
          getCurrentWindow().minimize();
        }).catch((e) => console.error("[Recording] Minimize failed:", e));
      }
    } catch (err) {
      const uiError = recordingErrorForUI(err);
      console.error("[Recording] Start failed:", err);
      if (shouldReportRecordingFailure(err)) void reportFailure("opnemen", "Opname starten mislukt", "recording_start_failed");
      setError(uiError instanceof Error ? uiError.message : String(uiError));
      setPhase("idle");
    }
  }

  async function handleImportAudio() {
    setError(null);
    try {
      const source = await open({
        multiple: false,
        filters: [{ name: "Audio", extensions: ["wav", "mp3", "m4a", "mp4", "aac", "flac", "ogg"] }],
      });
      if (!source || typeof source !== "string") return;
      setIsImporting(true);
      const filePath = await importAudio(source);
      if (settings.processing_mode === "local") {
        void processLocally(filePath, selectedProfileId || settings.default_profile_id, "microphone");
      } else {
        void uploadAndTrack(filePath, selectedProfileId || settings.default_profile_id, "microphone");
      }
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
      void reportFailure("transcriberen", "Audio importeren mislukt", "audio_import_failed");
    } finally {
      setIsImporting(false);
    }
  }

  async function handleStopRecording() {
    const pendingEmails = [...useRecordingStore.getState().pendingSeedAttendees];
    setPhase("stopping");

    try {
      const result = await stopRecording();
      const filePath = result.file_path || filePathRef.current;
      filePathRef.current = filePath;

      // The global handler resolves participants before resetting the store.
      // Use our snapshot for the directory prompt without clearing its inputs.

      if (pendingEmails.length > 0) {
        // Dedup: filter emails already in directory and the calendar account email (self, D-10)
        const candidates = newSeedCandidates(pendingEmails, calendarAccountEmail ?? undefined);
        if (candidates.length > 0) {
          setSeedCandidates(candidates);
        }
      }

      // Upload is triggered by the recording-stopped event listener, which fires
      // after the WAV file is fully finalized by the recording thread.
    } catch (err) {
      console.error("[Recording] Stop failed:", err);
      const uiError = recordingErrorForUI(err);
      if (shouldReportRecordingFailure(err)) void reportFailure("opnemen", "Opname stoppen mislukt", "recording_stop_failed");
      setError(uiError instanceof Error ? uiError.message : typeof uiError === "string" ? uiError : "Stoppen mislukt");
      setPhase("idle");
    }
  }

  async function handlePause() {
    try {
      await pauseRecording();
    } catch (error) {
      const uiError = recordingErrorForUI(error);
      setError(uiError instanceof Error ? uiError.message : "Pauzeren mislukt");
      if (shouldReportRecordingFailure(error)) void reportFailure("opnemen", "Pauzeren mislukt", "pause_failed");
    }
  }

  async function handleResume() {
    try {
      await resumeRecording();
    } catch (error) {
      const uiError = recordingErrorForUI(error);
      setError(uiError instanceof Error ? uiError.message : "Hervatten mislukt");
      if (shouldReportRecordingFailure(error)) void reportFailure("opnemen", "Hervatten mislukt", "resume_failed");
    }
  }

  const quickNote = useRecordingStore(s => s.quickNote);
  const setQuickNote = useRecordingStore(s => s.setQuickNote);
  const selectedParticipantIds = useRecordingStore(s => s.selectedParticipantIds);
  const recordingStartedAt = useRecordingStore(s => s.recordingStartedAt);
  const pausedAt = useRecordingStore(s => s.pausedAt);
  const pausedDuration = useRecordingStore(s => s.pausedDuration);
  const level = useAudioLevel();
  const [elapsed, setElapsed] = useState(0);
  const [panel, setPanel] = useState<"note" | "saved" | "youtube" | "people" | null>(null);
  const dialogRef = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    if (panel && panel !== "people") dialogRef.current?.showModal();
  }, [panel]);
  const isLive = phase === "recording" || phase === "paused";
  const isBusy = phase === "preparing" || phase === "stopping" || phase === "uploading";
  useEffect(() => {
    const tick = () => setElapsed(recordingStartedAt
      ? Math.max(0, Math.floor(((pausedAt ?? Date.now()) - recordingStartedAt - pausedDuration) / 1000)) : 0);
    tick();
    if (phase === "recording") {
      const id = setInterval(tick, 1000);
      return () => clearInterval(id);
    }
  }, [phase, recordingStartedAt, pausedAt, pausedDuration]);
  const duration = `${Math.floor(elapsed / 60).toString().padStart(2, "0")}:${(elapsed % 60).toString().padStart(2, "0")}`;
  const profileName = profiles.find(p => p.id === selectedProfileId)?.name ?? "Geen profiel";
  const status = phase === "recording" ? "OPNAME ACTIEF" : phase === "paused" ? "OPNAME GEPAUZEERD"
    : phase === "preparing" ? "OPNAME STARTEN" : phase === "stopping" ? "OPNAME STOPPEN" : "KLAAR OM OP TE NEMEN";

  async function handleKeepRecording() {
    if (!await confirm("Stoppen zonder te verwerken? De opname blijft beschikbaar bij Opgeslagen opnames.", "Opname stoppen", "Stoppen")) return;
    // Keep the session busy until its WAV is finalized, without starting processing.
    useRecordingStore.setState({ phase: "stopping", processOnStop: false });
    try {
      await stopRecording();
      saveQuickNote(filePathRef.current || useRecordingStore.getState().filePath || "", quickNote);
      useRecordingStore.getState().reset();
      // The widget closes itself on recording-stopped.
    } catch (err) {
      // The native stop command has finished with an error; retain the saved draft.
      useRecordingStore.getState().reset();
      closeWidgetWindow().catch((e) => console.error("[Recording] Widget close failed:", e));
      const uiError = recordingErrorForUI(err);
      if (shouldReportRecordingFailure(err)) void reportFailure("opnemen", "Opname stoppen mislukt", "recording_stop_failed");
      setError(uiError instanceof Error ? uiError.message : typeof uiError === "string" ? uiError : "Stoppen mislukt");
    }
  }

  return <div className="recording-studio">{confirmation}
    <div className={`studio-main${panel === "note" ? " notebook-open" : ""}`}>
    <section ref={workspaceRef} className="studio-workspace" style={workspaceStyle} aria-label="Opnamestudio">
      <header className="studio-topline">
        <span className={`studio-status ${phase}`} role="status"><i />{status}</span>
        <span className="studio-language">Spreektaal: Nederlands</span>
      </header>
      <div className="studio-notices">{error && <div className="error-banner" role="alert">{error}</div>}
      {!isLive && !isBusy && <MeetingDetectionBanner onRecord={() => {
        setMode("combined"); void handleStartRecording("combined");
      }} />}</div>
      <div className="studio-timer" aria-label={`Opnameduur ${duration}`}>{duration}</div>
      <div className="studio-listening"><span className="studio-mini-bars" aria-hidden="true">
        {Array.from({ length: 9 }, (_, i) => <i key={i} style={{ height: 3 + (phase === "recording" ? level / 100 * (14 - i) : 0) }} />)}
      </span><span>{phase === "recording" ? "Ik luister…" : phase === "paused" ? "Opname is gepauzeerd" : isBusy ? "Even geduld…" : "Klaar"}</span></div>
      <div className="studio-wave"><WaveformVisualizer levelsRef={audioLevelsRef} bandsRef={audioBandsRef} isActive={phase === "recording"} height={geometry.waveHeight} /></div>
      <div className="studio-transport">
        {isLive ? <>
          <div><button className="studio-round" onClick={phase === "paused" ? handleResume : handlePause}
            aria-label={phase === "paused" ? "Hervat opname" : "Pauzeer opname"}>{phase === "paused" ? <Play24Regular /> : <Pause24Regular />}</button>
            <span>{phase === "paused" ? "Hervat" : "Pauzeer"}</span></div>
          <div><button className="studio-round studio-stop" onClick={handleStopRecording} aria-label="Stop en verwerk"><Stop24Regular /></button><span>Stop en verwerk</span></div>
          <div><button className="studio-round" onClick={() => setPanel("note")} aria-label="Notitie maken"><Edit24Regular /></button><span>Notitie</span></div>
        </> : <div><button className="studio-round studio-record" onClick={() => void handleStartRecording()} disabled={isBusy} aria-label="Start opname"><span className="studio-record-dot" aria-hidden="true" /></button>
          <span>{isBusy ? "Even geduld…" : "Start opname"}</span></div>}
      </div>
      <div className="studio-controlbar">
        <label><WaveformIcon /><span><small>Bron</small><select aria-label="Bron" value={mode} disabled={isLive || isBusy} onChange={e => setMode(e.target.value as "combined" | "microphone")}>
          <option value="combined">Gecombineerd</option><option value="microphone">Microfoon</option>
        </select></span></label>
        <label><WaveformIcon /><span><small>Opnameprofiel</small><select aria-label="Opnameprofiel" value={selectedProfileId} onChange={e => setSelectedProfileId(e.target.value)}>
          {profiles.map(p => <option key={p.id} value={p.id}>{p.name}</option>)}
        </select></span></label>
        <div className="studio-transcription"><small>Transcriptie</small><span>{settings.processing_mode === "local" ? settings.whisper_model.startsWith("faster-whisper-") ? "Faster Whisper op deze pc" : settings.whisper_model.startsWith("parakeet-") ? "Parakeet op deze pc" : "Whisper op deze pc" : "ThoughtVault Cloud"}</span>
          <button className="studio-link" disabled={isLive || isBusy} onClick={() => navigate("/settings")}>Instellen</button></div>
      </div>
    </section>
    {panel === "note" && <div className="notebook-inset"><RecordingNotebook value={quickNote} onChange={setQuickNote} /></div>}
    </div>
    <aside className="studio-inspector">
      <section>
      <h2>Huidige opname</h2>
      <div className="studio-identity"><Person24Regular /><div><strong>{identityMode === "meeting" ? currentMeeting?.title : identityMode === "manual" ? identityTitle || "Nieuwe opname" : "Nieuwe opname"}</strong><span>{identityMode === "automatic" ? "Titel na verwerking" : "Titel blijft behouden"}</span></div></div>
      <div className="studio-identity-fields"><label className="flex-col gap-4">Titel
        <select className="select" value={identityMode} onChange={e => {
          const mode = e.target.value as "automatic" | "manual" | "meeting";
          useRecordingStore.setState({ recordingTitleMode: mode, ...(mode === "meeting" ? { activeMeeting: currentMeeting ?? null, pendingSeedAttendees: currentMeeting?.attendees ?? [] } : {}) });
        }}><option value="automatic">Automatisch na verwerking</option><option value="manual">Eigen titel</option>{currentMeeting && <option value="meeting">Titel van agendameeting</option>}</select>
      </label>
      {identityMode === "manual" && <label className="flex-col gap-4">Titel van deze opname<input className="input" value={identityTitle} onChange={e => useRecordingStore.setState({ recordingTitle: e.target.value })} /></label>}
      {identityMode === "meeting" && currentMeeting && <p className="settings-desc">Gekoppeld aan agenda-afspraak: {currentMeeting.title}</p>}
      </div><p className="studio-meta"><Tag24Regular />Tags na verwerking</p>
      <button className="studio-meta studio-people" onClick={() => setPanel("people")}><People24Regular />{selectedParticipantIds.length ? `${selectedParticipantIds.length} personen` : "Geen personen"}<span>＋</span></button>
      <p className="studio-meta"><DocumentText24Regular />Wordt na verwerking aangevuld</p>
      <section className="studio-live-panel"><h3><WaveformIcon />Live opname</h3>
        <dl><div><dt>Duur</dt><dd>{duration}</dd></div><div><dt>Geluidsniveau</dt><dd><span className="studio-level-bars" role="meter" aria-label="Geluidsniveau" aria-valuemin={0} aria-valuemax={100} aria-valuenow={phase === "recording" ? level : 0}>{Array.from({ length: 9 }, (_, i) => <i key={i} aria-hidden="true" style={{ height: 6 + i * 1.2, opacity: phase === "recording" && i < level * 9 / 100 ? 1 : .2 }} />)}</span></dd></div>
          <div><dt>Bron</dt><dd>{mode === "combined" ? "Gecombineerd" : "Microfoon"}</dd></div><div><dt>Profiel</dt><dd>{profileName}</dd></div></dl>
      </section>
      </section>
      <section>
      <h2>Snelle acties</h2>
      <div className="studio-actions">
        {isLive ? <><button onClick={() => setPanel("note")}><Edit24Regular />Notitie maken{quickNote.trim() && <span>●</span>}</button>
          <button onClick={() => setPanel("people")}><People24Regular />Deelnemers kiezen</button>
          {phase === "paused" && <button onClick={handleKeepRecording}><DocumentText24Regular />Bewaar zonder verwerken</button>}</>
          : <><button onClick={handleImportAudio} disabled={isImporting || isBusy}><ArrowUpload24Regular />{isImporting ? "Importeren…" : "Audiobestand importeren"}</button>
            {isYouTubeEnabled && <button onClick={() => setPanel("youtube")} disabled={isBusy}><Play24Regular />YouTube-video</button>}
            <button onClick={() => setPanel("saved")}><DocumentText24Regular />Opgeslagen opnames</button></>}
      </div>
      {settings.processing_mode === "cloud" && <label className="studio-premium"><input type="checkbox" checked={usePremium} onChange={e => setUsePremium(e.target.checked)} />Premium model</label>}
      <p className="studio-hint">{mode === "combined" ? "Microfoon en systeemgeluid worden opgenomen." : "Alleen je microfoon wordt opgenomen."} Transcriptie gebeurt na afloop.</p>
      </section>
    </aside>
    {panel === "people" && <ParticipantPicker onClose={() => setPanel(null)} />}
    {panel && panel !== "people" && panel !== "note" && <dialog ref={dialogRef} className="studio-dialog" aria-label={panel === "saved" ? "Opgeslagen opnames" : "YouTube-video"} onCancel={() => setPanel(null)}>
      <header><h2>{panel === "saved" ? "Opgeslagen opnames" : "YouTube-video"}</h2><button className="btn btn-secondary" onClick={() => setPanel(null)}>Sluiten</button></header>
      {panel === "saved" && <SavedRecordings initiallyExpanded />}
      {panel === "youtube" && <form onSubmit={e => { e.preventDefault(); void handleSubmitYouTube(); }}>
        <label>Video-URL<input className="input" type="url" value={youtubeURL} onChange={e => setYouTubeURL(e.target.value)} required placeholder="https://www.youtube.com/watch?v=…" /></label>
        <label>Template<select className="select" value={youtubeProfileId} onChange={e => setYouTubeProfileId(e.target.value)}>{profiles.map(p => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
        {youtubeError && <p role="alert" className="text-error">{youtubeError}</p>}
        <button className="btn btn-accent" disabled={isSubmittingYouTube}>{isSubmittingYouTube ? "Versturen…" : "Verwerken"}</button>
      </form>}
    </dialog>}
    {seedCandidates.length > 0 && <SeedReviewSheet candidates={seedCandidates} onClose={() => setSeedCandidates([])} />}
  </div>;
}

function MeetingDetectionBanner({ onRecord }: { onRecord: () => void }) {
  const [meetingApp, setMeetingApp] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    async function check() {
      try {
        const { detectMeetingApps } = await import("../services/tauriCommands");
        const apps = await detectMeetingApps();
        const running = apps.find((a) => a.is_running);
        if (!cancelled && running) {
          setMeetingApp(running.name);
        }
      } catch {
        // Meeting detection not available
      }
    }
    check();
    const interval = setInterval(check, 15000);
    return () => { cancelled = true; clearInterval(interval); };
  }, []);

  if (!meetingApp) return null;

  return (
    <div
      className="card card-static flex-row gap-10"
      style={{
        width: "100%",
        padding: "10px 14px",
        alignItems: "center",
        borderLeft: "3px solid var(--fill-accent)",
      }}
    >
      <VideoChat24Regular style={{ fontSize: 18, color: "var(--fill-accent)", flexShrink: 0 }} />
      <div className="flex-1" style={{ minWidth: 0 }}>
        <p style={{ fontSize: 13, fontWeight: 500, color: "var(--text-primary)" }}>
          {meetingApp} is actief
        </p>
        <p className="text-caption text-secondary">
          Wil je de vergadering opnemen?
        </p>
      </div>
      <button
        className="btn btn-accent flex-shrink-0"
        onClick={onRecord}
        style={{ padding: "6px 12px", fontSize: 12, minHeight: 32 }}
      >
        <MicRecord24Regular style={{ fontSize: 13 }} />
        Opnemen
      </button>
    </div>
  );
}


async function getRecordingsDir(): Promise<string> {
  const { invoke } = await import("@tauri-apps/api/core");
  return invoke<string>("get_recordings_dir");
}
