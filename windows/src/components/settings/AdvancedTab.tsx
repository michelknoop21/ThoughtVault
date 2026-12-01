import { useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { Globe24Regular } from "../ui/StudioIcons";
import { CardHead } from "./SettingsFields";

export function AdvancedTab() {
  const [settingsError, setSettingsError] = useState<string | null>(null);
  return <div className="settings-other">
    <header className="settings-section-header"><div><h2>Geavanceerd</h2><p>Opnametoegang op deze pc.</p></div></header>
    <div className="settings-group">
      <CardHead icon={<Globe24Regular />} title="Permissies" subtitle="Windows beheert de toegang tot je microfoon." />
      <div className="settings-row"><div><p className="settings-label">Microfoon en systeemaudio</p><p className="settings-desc">ThoughtVault controleert de microfoon bij het starten. Gecombineerd neemt ook het geluid van je videocall op.</p></div></div>
      <div className="settings-row"><button className="btn btn-secondary" onClick={() => invoke("open_microphone_settings").catch(() => setSettingsError("Open Windows-instellingen → Privacy en beveiliging → Microfoon."))}>Systeeminstellingen openen</button></div>
      {settingsError && <p className="settings-desc" role="alert">{settingsError}</p>}
    </div>
  </div>;
}
