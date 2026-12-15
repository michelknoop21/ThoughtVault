import { useEffect, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { create } from "zustand";
import { useRecordingStore } from "../stores/recordingStore";
import { useSettingsStore } from "../stores/settingsStore";
import { requireMainRecordingHandler } from "../services/mainRecordingLifetime";
import { getAudioDevices, getRecordingsDir, startRecording, stopRecording, pauseRecording, resumeRecording } from "../services/tauriCommands";
import { openWidgetWindow } from "../hooks/useWidgetWindow";
import { useToast } from "./ui/InfoBar";
import { DesktopDialog } from "./ui/DesktopDialog";

type Status = [string, string][];
const useConnection = create(() => ({ browsers: [] as string[], stores: [] as string[], connected: "", message: "" }));
const recording = useRecordingStore.getState;

export function VoysSettings() {
  const { voys_enabled: enabled, updateSettings } = useSettingsStore();
  const { browsers, stores, connected, message } = useConnection();
  return <div className="settings-group">
    <h3>Gespreksdetectie</h3>
    <div className="settings-row">
      <label htmlFor="voys" className="flex-1">Telefoongesprekken automatisch herkennen</label>
      <label className="toggle-switch">
        <input id="voys" type="checkbox" role="switch" checked={!!enabled}
          onChange={event => updateSettings({ voys_enabled: event.target.checked })} />
        <span className="toggle-slider" />
      </label>
    </div>
    {enabled && <>
      <p>ThoughtVault kan herkennen wanneer je via Voys belt en je vragen of je het gesprek wilt opnemen.</p>
      {browsers.map(name => <p key={name}>{name} • {connected.includes(name.toLowerCase()) ? "Verbonden" : stores.includes(name) ?
        <button className="btn" onClick={() => invoke("voys_install", { browser: name }).catch(() => useToast.getState().show("Browser openen mislukt", "error"))}>Installeren in {name}</button>
        : "Extensie nog niet beschikbaar in de winkel"}</p>)}
      <p className="settings-desc">{message}</p>
      <p className="settings-desc">Houd het gespreksscherm open. Bij verbindingsverlies stopt de opname.</p>
    </>}
  </div>;
}

async function readCall() {
  const status = await invoke<Status>("voys_status");
  const connected = status.map(([name]) => name).join(",");
  if (connected !== useConnection.getState().connected) useConnection.setState({ connected });
  const calls = status.filter(([, state]) => state !== "idle");
  return calls.length === 1 ? calls[0][1] : "";
}

export function VoysMonitor() {
  const enabled = useSettingsStore(s => s.voys_enabled);
  const phase = useRecordingStore(s => s.phase);
  const [offer, setOffer] = useState("");
  const ignored = useRef("");
  const owned = useRef<{ id: string; path: string; autoPaused: boolean; previous: Pick<ReturnType<typeof recording>, "mode" | "selectedProfileId"> } | null>(null);

  useEffect(() => {
    let disposed = false;
    let timer: number;
    async function poll() {
      const state = enabled ? await readCall().catch(() => "") : "";
      if (disposed) return;
      const [action, id] = state.split(":");
      const store = recording();
      const session = owned.current;
      try {
        if (session && (store.filePath !== session.path || store.phase === "idle" || store.phase === "stopping")) {
          if (store.phase === "idle") {
            useRecordingStore.setState(session.previous);
            owned.current = null;
          } else if (store.phase !== "stopping") owned.current = null;
        } else if (session && session.id !== id) {
          await stopRecording();
        } else if (session && action === "hold" && store.phase === "recording") {
          await pauseRecording();
          session.autoPaused = true;
        } else if (session && action === "active" && session.autoPaused && store.phase === "paused") {
          await resumeRecording();
          session.autoPaused = false;
        }
      } catch {
        useToast.getState().show("Controleer de opname. De gespreksstatus kon niet worden toegepast.", "error");
        if (session && recording().filePath === session.path) await stopRecording().catch(() => {});
      }
      if (disposed) return;
      setOffer(action === "active" && id !== ignored.current && recording().phase === "idle" ? id : "");
      if (enabled || owned.current) timer = window.setTimeout(poll, 150);
    }
    void poll();
    if (enabled !== undefined) {
      void invoke<[string[], string[]]>("voys_configure", { enabled }).then(async ([browsers, stores]) => {
        if (!enabled || disposed) return;
        const devices = await getAudioDevices();
        if (!disposed) useConnection.setState({ browsers, stores, message: !browsers.length ? "Installeer Chrome of Edge." :
          devices.some(d => d.is_input && d.is_default) ? "Microfoon gevonden. De audiotoegang wordt bij de opname gecontroleerd." : "Controleer je standaardmicrofoon." });
      }).catch(() => useConnection.setState({ message: "Controleer de browserkoppeling en audiotoegang." }));
    }
    return () => { disposed = true; window.clearTimeout(timer); };
  }, [enabled]);

  useEffect(() => {
    if (offer) void getCurrentWindow().show().then(() => getCurrentWindow().setFocus()).catch(console.error);
  }, [offer]);

  function dismiss() {
    ignored.current = offer;
    setOffer("");
  }

  async function accept() {
    dismiss();
    const store = recording();
    if (store.phase !== "idle") return;
    store.setPhase("preparing");
    try {
      const current = await requireMainRecordingHandler();
      const dir = await getRecordingsDir();
      if (await readCall() !== "active:" + offer || !current() || !useSettingsStore.getState().voys_enabled) {
        store.setPhase("idle");
        return;
      }
      const path = await startRecording(null, "combined", dir, offer);
      owned.current = { id: offer, path, autoPaused: false, previous: { mode: store.mode, selectedProfileId: store.selectedProfileId } };
      useRecordingStore.setState({ filePath: path, mode: "combined", selectedProfileId: "klantgesprek", phase: "recording", processOnStop: true });
      store.startTimer();
      void openWidgetWindow().catch(console.error);
      if (!useSettingsStore.getState().voys_enabled) await stopRecording();
    } catch {
      if (!owned.current) store.setPhase("idle");
      useToast.getState().show("Controleer de microfoon en systeemaudio voor je gesprek.", "error");
    }
  }

  if (!offer || phase !== "idle" || !enabled) return null;
  return <DesktopDialog label="Telefoongesprek gedetecteerd" className="td-overlay" onClose={dismiss}>
    <div className="td-tags-dialog">
      <h3>Telefoongesprek gedetecteerd</h3>
      <p>Wil je dit gesprek opnemen en laten uitwerken?</p>
      <button className="btn btn-primary" onClick={accept}>Opnemen</button>
      <button className="btn" onClick={dismiss}>Negeren</button>
    </div>
  </DesktopDialog>;
}
