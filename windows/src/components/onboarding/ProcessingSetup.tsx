import { useEffect, useRef, useState } from "react";
import { open } from "@tauri-apps/plugin-shell";
import { useSettingsStore } from "../../stores/settingsStore";
import { checkLocalSetup, checkOpenRouterSetup, type LocalSetup } from "../../services/processingSetup";
import { deleteCredential, loadCredential, storeCredential } from "../../services/tauriCommands";
import { OPENROUTER_API_URL, rememberReportedPrices } from "../../services/suggestedModels";
import { DesktopDialog } from "../ui/DesktopDialog";
import type { AppSettings } from "../../types";
import "../../styles/onboarding.css";

const KEY = "openrouter_api_key";
const ONLINE_NOTICE = "Je audio gaat naar OpenRouter om uit te schrijven. De uitgeschreven tekst gaat naar OpenRouter om notulen te maken. Gebruik kan geld kosten.";

export function ProcessingDestinations({ speech, minutes }: { speech: string; minutes: string }) {
  return <dl className="processing-destinations">
    <div><dt>Opname uitschrijven</dt><dd>{speech}</dd></div>
    <div><dt>Notulen maken</dt><dd>{minutes}</dd></div>
  </dl>;
}

export function ProcessingSetup({ firstRun = false, onDone, onClose }: {
  firstRun?: boolean;
  onDone: () => void;
  onClose: () => void;
}) {
  const [step, setStep] = useState<"choice" | "prepare" | "confirm">("choice");
  const [choice, setChoice] = useState<"local" | "online">();
  const [local, setLocal] = useState<LocalSetup>();
  const [saved, setSaved] = useState(false);
  const [draft, setDraft] = useState("");
  const [replaceKey, setReplaceKey] = useState(false);
  const [patch, setPatch] = useState<Partial<AppSettings>>();
  const [tested, setTested] = useState<{ key: string; previous: string | null; textModels: unknown[] }>();
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const inFlight = useRef(false);
  const heading = useRef<HTMLHeadingElement>(null);
  const settings = useSettingsStore();
  const mounted = useRef(false);

  useEffect(() => {
    mounted.current = true;
    void checkLocalSetup(useSettingsStore.getState()).then(result => { if (mounted.current) setLocal(result); });
    void loadCredential(KEY).then(key => { if (mounted.current) setSaved(Boolean(key)); }).catch(() => {});
    return () => { mounted.current = false; };
  }, []);
  useEffect(() => { heading.current?.focus(); }, [step]);

  function go(next: typeof step) {
    setError("");
    setPatch(undefined);
    setTested(undefined);
    setStep(next);
  }

  async function prepare() {
    if (!choice || inFlight.current) return;
    inFlight.current = true;
    setBusy(true);
    setError("");
    try {
      const current = useSettingsStore.getState();
      if (choice === "local") {
        const result = await checkLocalSetup(current);
        if (!mounted.current) return;
        setLocal(result);
        if ("reason" in result) throw new Error(result.reason);
        setPatch(result.patch);
      } else {
        const previous = await loadCredential(KEY);
        const key = replaceKey || !saved ? draft.trim() : previous;
        if (!key) throw new Error("Vul je OpenRouter-sleutel in om beide taken te controleren.");
        const result = await checkOpenRouterSetup(key, current);
        if (!mounted.current) return;
        setPatch(result.patch);
        setTested({ key, previous, textModels: result.textModels });
      }
      setStep("confirm");
    } catch (issue) {
      if (mounted.current) setError(issue instanceof Error ? issue.message : "De controle is mislukt. Probeer opnieuw.");
    } finally { inFlight.current = false; if (mounted.current) setBusy(false); }
  }

  async function save() {
    if (!patch || inFlight.current) return;
    inFlight.current = true;
    setBusy(true);
    setError("");
    try {
      if (tested && await loadCredential(KEY) !== tested.previous) {
        setError("De opgeslagen sleutel is gewijzigd. Ga terug en controleer de sleutel opnieuw.");
        return;
      }
      const replace = tested && tested.key !== tested.previous ? tested : undefined;
      if (replace) await storeCredential(KEY, replace.key);
      const current = useSettingsStore.getState();
      const previous = Object.fromEntries(Object.keys(patch).map(key => [key, current[key as keyof AppSettings]]));
      try {
        current.updateSettings(patch);
      } catch {
        // Zustand writes to storage after updating memory.
        try { current.updateSettings(previous); } catch { /* The previous choices are back in memory. */ }
        if (replace) {
          if (replace.previous) await storeCredential(KEY, replace.previous);
          else await deleteCredential(KEY);
        }
        throw new Error("Instellingen konden niet worden bewaard.");
      }
      if (tested) rememberReportedPrices(OPENROUTER_API_URL, tested.textModels);
      onDone();
    } catch {
      if (mounted.current) setError("Opslaan is mislukt. Controleer of Windows de sleutel en instellingen kan bewaren en probeer opnieuw.");
    } finally { inFlight.current = false; if (mounted.current) setBusy(false); }
  }

  const reason = local && "reason" in local ? local.reason
    : "De snelheid van beide lokale taken is op deze pc nog niet vastgesteld.";
  const destination = choice === "local" ? "Op deze pc" : "Via OpenRouter";

  const content = <div className="onb-content processing-setup">
    <h1 className="onb-title" tabIndex={-1} ref={heading}>{step === "choice" ? "Waar wil je de opname en notulen verwerken?"
      : step === "prepare" ? "Maak je keuze gebruiksklaar" : "Controleer je keuze"}</h1>
    {step === "choice" && <>
      <p className="onb-note"><strong>Advies voor deze pc: Online via OpenRouter.</strong>{" "}
        Je laptop hoeft de opname en de notulen dan niet zelf te verwerken. {reason}</p>
      <fieldset className="processing-options">
        <legend>Kies waar het werk gebeurt</legend>
        <label><input type="radio" name="processing" checked={choice === "local"} onChange={() => setChoice("local")} /> Op dit apparaat</label>
        <label><input type="radio" name="processing" checked={choice === "online"} onChange={() => setChoice("online")} /> Online via OpenRouter</label>
      </fieldset>
      {choice === "online" && <p className="onb-note">{ONLINE_NOTICE}</p>}
    </>}
    {step === "prepare" && (choice === "local"
      ? <p className="onb-note">ThoughtVault controleert of beide lokale modellen klaarstaan. {local && "reason" in local && local.reason}</p>
      : <>
        <p className="onb-note">{ONLINE_NOTICE}</p>
        {saved && !replaceKey
          ? <div><p>Je opgeslagen OpenRouter-sleutel wordt voor beide taken gebruikt.</p>
            <button type="button" className="btn btn-ghost" disabled={busy} onClick={() => setReplaceKey(true)}>Andere sleutel gebruiken</button></div>
          : <label className="onb-field">OpenRouter-sleutel
            <input className="input" type="password" autoComplete="off" disabled={busy}
              value={draft} onChange={event => setDraft(event.target.value)} />
          </label>}
        <button type="button" className="btn btn-ghost" disabled={busy}
          onClick={() => void open("https://openrouter.ai/settings/keys").catch(() => setError("Open openrouter.ai/settings/keys in je browser."))}>OpenRouter-sleutels beheren</button>
      </>)}
    {step === "confirm" && <>
      <ProcessingDestinations speech={destination} minutes={destination} />
      {choice === "online" && <p className="onb-note">{ONLINE_NOTICE}</p>}
      {settings.notulen_fallback_provider && <p className="onb-note">Bij een fout schakelt ThoughtVault met deze keuze niet over naar een andere aanbieder.</p>}
    </>}
    {error && <p role="alert" className="onb-note">{error}</p>}
    <div className="onb-footer">
      <button type="button" className="btn btn-ghost" disabled={busy} onClick={() => {
        if (step === "choice") onClose();
        else go(step === "confirm" ? "prepare" : "choice");
      }}>{step === "choice" ? (firstRun ? "Later instellen" : "Annuleren") : "Terug"}</button>
      <button type="button" className="btn btn-accent" disabled={busy || (step === "choice" && !choice)}
        onClick={() => step === "choice" ? go("prepare") : void (step === "prepare" ? prepare() : save())}>
        {busy ? "Even geduld…" : step === "confirm" ? "Instelling opslaan" : step === "prepare" ? "Controleren" : "Volgende"}
      </button>
    </div>
  </div>;
  return firstRun ? content : <DesktopDialog label="Instelling wijzigen" className="processing-setup-dialog"
    onClose={() => { if (!inFlight.current) onClose(); }}>{content}</DesktopDialog>;
}
