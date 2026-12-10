import { useEffect, useState } from "react";
import { useSearchParams } from "react-router-dom";
import { listen } from "@tauri-apps/api/event";
import { Settings24Regular, WaveformIcon, MicRecord24Regular, DocumentText24Regular, VaultIcon } from "../components/ui/StudioIcons";
import { GeneralTab } from "../components/settings/GeneralTab";
import { ProcessingTab } from "../components/settings/ProcessingTab";
import { NotulenTab } from "../components/settings/NotulenTab";
import { ObsidianTab } from "../components/settings/ObsidianTab";
import { ProspectFlowTab } from "../components/settings/ProspectFlowTab";
import { McpTab } from "../components/settings/McpTab";
import { AccountTab } from "../components/settings/AccountTab";
import { AdvancedTab } from "../components/settings/AdvancedTab";
import { BrandingTab } from "../components/settings/BrandingTab";
import { PersonalCorrections } from "../components/settings/PersonalCorrections";
import { ProcessingDestinations, ProcessingSetup } from "../components/onboarding/ProcessingSetup";
import { currentDestinations, minutesDestination } from "../services/processingSetup";
import { useSettingsStore } from "../stores/settingsStore";
import { useCredentialRevision } from "../services/credentialEvents";

const TABS = [
  { id: "opnemen", name: "Opnemen", icon: <MicRecord24Regular /> },
  { id: "verwerking", name: "Uitschrijven en notulen", icon: <WaveformIcon /> },
  { id: "profielen", name: "Profielen en opmaak", icon: <DocumentText24Regular /> },
  { id: "opslag", name: "Opslag en koppelingen", icon: <VaultIcon /> },
  { id: "app", name: "App en ondersteuning", icon: <Settings24Regular /> },
] as const;

const LEGACY_TABS: Record<string, (typeof TABS)[number]["id"]> = {
  geavanceerd: "opnemen", notulen: "profielen", huisstijlen: "profielen",
  obsidian: "opslag", account: "app", algemeen: "app",
};

function ProcessingSettings() {
  const [setup, setSetup] = useState(false);
  const [advanced, setAdvanced] = useState(false);
  const [downloadRevision, setDownloadRevision] = useState(0);
  const openRouterRevision = useCredentialRevision("openrouter_api_key");
  const openAIRevision = useCredentialRevision("openai_api_key");
  const anthropicRevision = useCredentialRevision("anthropic_api_key");
  const groqRevision = useCredentialRevision("groq_api_key");
  const ollamaRevision = useCredentialRevision("ollama_api_key");
  const customRevision = useCredentialRevision("custom_stt_api_key");
  const settings = useSettingsStore();
  const [destinations, setDestinations] = useState<[string, string]>(["Controleren…", "Controleren…"]);
  useEffect(() => {
    const listener = listen("whisper-download-finished", () => setDownloadRevision(value => value + 1));
    return () => { void listener.then(unlisten => unlisten()).catch(() => {}); };
  }, []);
  useEffect(() => {
    let current = true;
    void currentDestinations(settings).then(values => { if (current) setDestinations(values); });
    return () => { current = false; };
  }, [settings, setup, advanced, downloadRevision, openRouterRevision, openAIRevision, anthropicRevision, groqRevision, ollamaRevision, customRevision]);

  return <>
    <header className="settings-section-header"><h2>Uitschrijven en notulen</h2></header>
    <section className="northstar-card processing-overview">
      <ProcessingDestinations speech={destinations[0]} minutes={destinations[1]} />
      {settings.notulen_fallback_provider && <p>Bij een fout bij het maken van notulen: {minutesDestination(settings.notulen_fallback_provider, settings)}.</p>}
      <div className="action-row">
        <button className="btn btn-accent" onClick={() => { setAdvanced(false); setSetup(true); }}>Instelling wijzigen</button>
        <button className="btn btn-secondary" aria-expanded={advanced} onClick={() => setAdvanced(value => !value)}>Zelf modellen kiezen</button>
      </div>
    </section>
    {advanced && <ProcessingTab />}
    {setup && <ProcessingSetup onDone={() => setSetup(false)} onClose={() => setSetup(false)} />}
  </>;
}

export function SettingsPage() {
  const [params, setParams] = useSearchParams();
  const requested = params.get("tab") ?? "verwerking";
  const tab = TABS.find(item => item.id === (LEGACY_TABS[requested] ?? requested))?.id ?? "verwerking";
  const branding = requested === "huisstijlen";

  function select(id: string) {
    setParams(previous => {
      const updated = new URLSearchParams(previous);
      updated.set("tab", id);
      return updated;
    });
  }

  return <div className="page-scroll northstar-settings">
    <h1>Instellingen</h1>
    <nav className="settings-tabs" aria-label="Instellingen">{TABS.map(({ id, name, icon }) =>
      <button key={id} aria-current={tab === id ? "page" : undefined} className={tab === id ? "active" : ""} onClick={() => select(id)}>{icon}{name}</button>
    )}</nav>
    {tab === "opnemen" && <AdvancedTab />}
    {tab === "verwerking" && <ProcessingSettings />}
    {tab === "profielen" && <>
      <div className="action-row">
        <button className="btn btn-secondary" aria-pressed={!branding} onClick={() => select("profielen")}>Profielen en woordenlijst</button>
        <button className="btn btn-secondary" aria-pressed={branding} onClick={() => select("huisstijlen")}>Huisstijlen</button>
      </div>
      {branding ? <BrandingTab /> : <><NotulenTab /><PersonalCorrections /></>}
    </>}
    {tab === "opslag" && <><ObsidianTab /><ProspectFlowTab /><McpTab /></>}
    {tab === "app" && <><GeneralTab /><AccountTab /></>}
  </div>;
}
