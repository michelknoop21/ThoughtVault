import { useState, useEffect, useMemo, useRef } from "react";
import {
  Delete24Regular,
  ArrowSync24Regular,
  BinRecycle24Regular,
  Folder24Regular,
  Search24Regular,
  DocumentText24Regular,
  MicRecord24Regular,
  MoreHorizontal24Regular,
} from "../ui/StudioIcons";
import {
  listRecordings,
  deleteRecording,
  cleanupOldRecordings,
  getRecordingsDir,
  type RecordingFile,
} from "../../services/tauriCommands";
import { uploadAndTrack } from "../../services/uploadAndTrack";
import { processLocally } from "../../services/localPipeline";
import { useSettingsStore } from "../../stores/settingsStore";
import { useTaskHistory, type TaskHistoryEntry } from "../../services/taskHistory";
import { isLocalId, useLocalTranscriptsStore } from "../../stores/localTranscriptsStore";
import { useToast } from "../ui/InfoBar";
import { useConfirmation } from "../ui/useConfirmation";
import { RECORDING_RETENTION_DAYS } from "../../services/recordingRetention";
import "./SavedRecordings.css";

// Non-breaking space keeps number and unit on one line when the details wrap.
function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes}\u00A0B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)}\u00A0KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)}\u00A0MB`;
}

function formatDuration(seconds: number | null): string {
  if (!seconds) return "--:--";
  const m = Math.floor(seconds / 60);
  const s = Math.floor(seconds % 60);
  return `${m}:${s.toString().padStart(2, "0")}`;
}

function formatDate(timestamp: number): string {
  return new Date(timestamp * 1000).toLocaleDateString("nl-NL", {
    weekday: "short",
    day: "numeric",
    month: "short",
    hour: "2-digit",
    minute: "2-digit",
  });
}

const baseName = (path: string) => path.split(/[\\/]/).pop() ?? path;

/** Readable name from the file name, used when no note title is known. */
export function readableName(filename: string): string {
  const base = filename.replace(/\.[^.]+$/, "");
  const imported = /^import_\d+_(.+)$/.exec(base);
  if (imported) return imported[1];
  // Windows imports get a random suffix (import_Ab3xQz) and no original name.
  if (/^import_[^_]+$/.test(base)) return "Geïmporteerde opname";
  if (base.startsWith("combined_")) return "Opname (microfoon en systeemgeluid)";
  if (base.startsWith("system_audio_")) return "Opname (alleen systeemgeluid)";
  if (base.startsWith("recording_")) return "Opname (alleen microfoon)";
  return base;
}

function monthTitle(timestamp: number): string {
  const date = new Date(timestamp * 1000);
  const now = new Date();
  if (date.getFullYear() === now.getFullYear() && date.getMonth() === now.getMonth()) return "Deze maand";
  return date.toLocaleDateString("nl-NL", { month: "long", year: "numeric" });
}

export function SavedRecordings({
  onReprocess,
  initiallyExpanded = false,
}: {
  onReprocess?: (filePath: string) => void;
  initiallyExpanded?: boolean;
}) {
  const [recordings, setRecordings] = useState<RecordingFile[]>([]);
  const [isLoading, setIsLoading] = useState(false);
  const [optimizeAudio, setOptimizeAudio] = useState(false);
  const [expanded, setExpanded] = useState(initiallyExpanded);
  const settings = useSettingsStore();
  const toast = useToast();
  const { confirm, confirmation } = useConfirmation();
  const [query, setQuery] = useState("");
  // Narrow windows show both row actions in one menu; holds the path of the open menu.
  const [menuPath, setMenuPath] = useState<string | null>(null);
  // Opens the menu upward when there is no room below the row inside the scrolling list.
  const [menuUp, setMenuUp] = useState(false);
  const history = useTaskHistory((state) => state.entries);
  const localNotes = useLocalTranscriptsStore((state) => state.items);
  const menuRef = useRef<HTMLDivElement | null>(null);

  // Task history links a recording to its note; the note store has its current title,
  // so a renamed note shows its new title and a deleted one no longer counts.
  const notes = useMemo(() => {
    const current = new Map(localNotes.map((note) => [note.id, note]));
    const byName = new Map<string, { title: string; entry: TaskHistoryEntry }>();
    for (const entry of history) {
      if (!entry.audio_path || entry.status !== "completed") continue;
      const name = baseName(entry.audio_path);
      if (byName.has(name)) continue;
      const note = current.get(entry.transcript_id);
      if (!note && localNotes.length > 0 && isLocalId(entry.transcript_id)) continue;
      byName.set(name, { title: note?.title ?? entry.title, entry });
    }
    return byName;
  }, [history, localNotes]);

  const titleOf = (file: RecordingFile) => notes.get(file.filename)?.title?.trim() || readableName(file.filename);

  // The row menu closes on Escape (without closing the dialog) and on a click outside it.
  useEffect(() => {
    if (!menuPath) return;
    const onPointer = (event: PointerEvent) => {
      if (!menuRef.current?.contains(event.target as Node)) setMenuPath(null);
    };
    const onKey = (event: KeyboardEvent) => {
      if (event.key !== "Escape") return;
      event.preventDefault();
      event.stopPropagation();
      setMenuPath(null);
      menuRef.current?.querySelector<HTMLButtonElement>("button")?.focus();
    };
    document.addEventListener("pointerdown", onPointer, true);
    document.addEventListener("keydown", onKey, true);
    return () => {
      document.removeEventListener("pointerdown", onPointer, true);
      document.removeEventListener("keydown", onKey, true);
    };
  }, [menuPath]);

  const sections = useMemo(() => {
    const needle = query.trim().toLowerCase();
    const result: { title: string; items: RecordingFile[] }[] = [];
    for (const file of recordings) {
      if (needle && !file.filename.toLowerCase().includes(needle) && !titleOf(file).toLowerCase().includes(needle)) continue;
      const title = monthTitle(file.created_at);
      const last = result[result.length - 1];
      if (last?.title === title) last.items.push(file); else result.push({ title, items: [file] });
    }
    return result;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [recordings, query, notes]);
  const shown = sections.reduce((sum, section) => sum + section.items.length, 0);

  useEffect(() => {
    if (expanded) loadRecordings();
  }, [expanded]);

  async function loadRecordings() {
    setIsLoading(true);
    try {
      const dir = await getRecordingsDir();
      const files = await listRecordings(dir);
      setRecordings(files.sort((a, b) => b.created_at - a.created_at));
    } catch {
      setRecordings([]);
    } finally {
      setIsLoading(false);
    }
  }

  async function handleDelete(file: RecordingFile) {
    if (!await confirm(`“${file.filename}” wordt definitief verwijderd.`, "Opname verwijderen", "Verwijderen")) return;
    try {
      await deleteRecording(file.path);
      setRecordings((prev) => prev.filter((r) => r.path !== file.path));
      toast.show("Opname verwijderd", "success");
    } catch {
      toast.show("Verwijderen mislukt", "error");
    }
  }

  async function handleCleanup() {
    if (!await confirm(`Alle opnames ouder dan ${RECORDING_RETENTION_DAYS} dagen worden definitief verwijderd.`, "Oude opnames opruimen", "Opruimen")) return;
    try {
      const dir = await getRecordingsDir();
      const count = await cleanupOldRecordings(dir, RECORDING_RETENTION_DAYS);
      toast.show(`${count} oude opname${count !== 1 ? "s" : ""} verwijderd`, "success");
      await loadRecordings();
    } catch {
      toast.show("Opruimen mislukt", "error");
    }
  }

  async function handleReprocess(file: RecordingFile) {
    if (onReprocess) {
      onReprocess(file.path);
      return;
    }
    // Local mode: process fully on-device, mirroring the recording handler.
    if (settings.processing_mode === "local") {
      toast.show("Lokale verwerking gestart, voortgang zichtbaar in de verwerkingsbalk", "success");
      await processLocally(
        file.path,
        settings.default_profile_id,
        settings.default_recording_mode,
        [],
        file.duration_seconds ?? 0,
        undefined,
        optimizeAudio,
      );
      return;
    }
    toast.show("Upload gestart, voortgang zichtbaar in de verwerkingsbalk", "success");
    await uploadAndTrack(
      file.path,
      settings.default_profile_id,
      settings.default_recording_mode,
    );
  }

  if (!expanded) {
    return (
      <button
        onClick={() => setExpanded(true)}
        className="btn btn-secondary"
        style={{ fontSize: 12, gap: 6, display: "flex", alignItems: "center" }}
      >
        <Folder24Regular style={{ fontSize: 14 }} />
        Opgeslagen opnames
      </button>
    );
  }

  const countLabel = shown === recordings.length
    ? `${recordings.length} ${recordings.length === 1 ? "opname" : "opnames"}`
    : `${shown} van ${recordings.length}`;

  return (
    <div className="card card-static saved-recordings" style={{ width: "100%", padding: 0, overflow: "hidden" }}>
      {confirmation}
      {/* Toolbar: the dialog already carries the title */}
      <div className="saved-toolbar">
        <div className="saved-search">
          <Search24Regular aria-hidden />
          <input
            aria-label="Zoek opnames"
            placeholder="Zoek op titel of bestandsnaam"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
          />
        </div>
        <span className="saved-count">{countLabel}</span>
        <div className="saved-tools">
          <button className="icon-btn icon-btn-sm" onClick={handleCleanup} title={`Opnames ouder dan ${RECORDING_RETENTION_DAYS} dagen verwijderen`}>
            <BinRecycle24Regular style={{ fontSize: 14 }} />
          </button>
          <button className="icon-btn icon-btn-sm" onClick={loadRecordings} title="Vernieuwen">
            <ArrowSync24Regular style={{ fontSize: 14 }} />
          </button>
          <button className="icon-btn icon-btn-sm" onClick={() => setExpanded(false)} title="Inklappen" style={{ fontSize: 12, fontWeight: 600 }}>
            &times;
          </button>
        </div>
      </div>
      {settings.processing_mode === "local" && (
        <label className="saved-option">
          <input type="checkbox" checked={optimizeAudio} onChange={e => setOptimizeAudio(e.target.checked)} />
          Audio optimaliseren bij opnieuw transcriberen
        </label>
      )}

      {/* List: every recording, grouped by month */}
      <div className="saved-list">
        {isLoading ? (
          <p className="saved-empty text-caption text-secondary">Laden...</p>
        ) : recordings.length === 0 ? (
          <p className="saved-empty text-caption text-secondary">Nog geen opgeslagen opnames</p>
        ) : shown === 0 ? (
          <p className="saved-empty text-caption text-secondary">Geen opnames gevonden voor ‘{query}’</p>
        ) : (
          sections.map((section) => (
            <section key={section.title}>
              <p className="saved-month">{section.title}</p>
              {section.items.map((file) => {
                const note = notes.get(file.filename);
                return (
                  <div key={file.path} className="saved-row">
                    <span aria-hidden className={`saved-icon${note ? " has-note" : ""}`}>
                      {note ? <DocumentText24Regular /> : <MicRecord24Regular />}
                    </span>
                    <div className="saved-text" title={file.filename}>
                      <p className="saved-title">{titleOf(file)}</p>
                      <p className="saved-meta">
                        {formatDate(file.created_at)} · {formatDuration(file.duration_seconds)} · {formatBytes(file.size_bytes)}
                        {/* Non-breaking spaces keep the phrase together when the details wrap. */}
                        {note ? "" : " · nog\u00A0geen\u00A0notulen"}
                      </p>
                    </div>
                    <button className="saved-reprocess" onClick={() => handleReprocess(file)} title="Opnieuw verwerken">
                      <ArrowSync24Regular aria-hidden />
                      <span>Opnieuw verwerken</span>
                    </button>
                    <button
                      className="icon-btn icon-btn-sm saved-delete"
                      onClick={() => handleDelete(file)}
                      title="Verwijderen"
                      style={{ color: "var(--text-error)" }}
                    >
                      <Delete24Regular style={{ fontSize: 13 }} />
                    </button>
                    <div className="saved-more" ref={menuPath === file.path ? menuRef : undefined}>
                      <button
                        className="icon-btn icon-btn-sm"
                        onClick={(event) => {
                          const list = event.currentTarget.closest(".saved-list")?.getBoundingClientRect();
                          const row = event.currentTarget.getBoundingClientRect();
                          setMenuUp(!!list && row.bottom + 96 > list.bottom);
                          setMenuPath(menuPath === file.path ? null : file.path);
                        }}
                        title="Meer opties"
                        aria-label={`Acties voor ${titleOf(file)}`}
                        aria-expanded={menuPath === file.path}
                        aria-haspopup="menu"
                      >
                        <MoreHorizontal24Regular style={{ fontSize: 15 }} />
                      </button>
                      {menuPath === file.path && (
                        <div className={`context-menu saved-more-menu${menuUp ? " up" : ""}`} role="menu">
                          <button className="context-menu-item" role="menuitem" onClick={() => { setMenuPath(null); handleReprocess(file); }}>
                            <ArrowSync24Regular />Opnieuw verwerken
                          </button>
                          <button className="context-menu-item context-menu-item-danger" role="menuitem" onClick={() => { setMenuPath(null); handleDelete(file); }}>
                            <Delete24Regular />Verwijderen
                          </button>
                        </div>
                      )}
                    </div>
                  </div>
                );
              })}
            </section>
          ))
        )}
        <p className="saved-footnote">
          Opnames blijven staan tot je ze verwijdert. De prullenbak bovenaan verwijdert alle opnames ouder dan {RECORDING_RETENTION_DAYS} dagen.
        </p>
      </div>
    </div>
  );
}
