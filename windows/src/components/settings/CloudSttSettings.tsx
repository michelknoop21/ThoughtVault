import { useEffect, useState } from "react";
import { CLOUD_STT_PRESETS, cloudSttChoices, cloudSttGroups, cloudSttKeeps, cloudSttLabel, type CloudSttProvider } from "../../types";
import { useSettingsStore } from "../../stores/settingsStore";
import { useCredentialRevision } from "../../services/credentialEvents";
import { openRouterKeyModels, openRouterModelNames } from "../../services/openRouterModels";
import { SettingsField, CredentialField } from "./SettingsFields";

/** Provider, model, base URL and key for the opt-in cloud transcription engine (DEC-074). */
export function CloudSttSettings() {
  const settings = useSettingsStore();
  const provider = settings.cloud_stt_provider;
  const preset = CLOUD_STT_PRESETS[provider] ?? CLOUD_STT_PRESETS.openai;
  // OpenRouter limits transcription models per key; without its list only the presets would show.
  const [listed, setListed] = useState<string[]>([]);
  const choices = cloudSttChoices(provider, listed);
  const groups = cloudSttGroups(provider, listed, openRouterModelNames);
  const option = (m: string) => <option key={m} value={m}>{cloudSttLabel(m, openRouterModelNames)}</option>;
  const revision = useCredentialRevision("openrouter_api_key");
  useEffect(() => {
    setListed([]);
    if (provider !== "openrouter") return;
    let current = true;
    void openRouterKeyModels("transcription").then(models => {
      if (!current) return;
      setListed(models);
      const model = useSettingsStore.getState().cloud_stt_model;
      if (models.length && !models.includes(model)) settings.updateSettings({ cloud_stt_model: cloudSttChoices("openrouter", models)[0] });
    });
    return () => { current = false; };
  }, [provider, revision]);

  function selectProvider(id: CloudSttProvider) {
    const models = CLOUD_STT_PRESETS[id].models;
    settings.updateSettings({
      cloud_stt_provider: id,
      cloud_stt_model: cloudSttKeeps(id, settings.cloud_stt_model) ? settings.cloud_stt_model : models[0] ?? settings.cloud_stt_model,
    });
  }

  return <div style={{ padding: "0 20px 12px" }}>
    <div className="action-row" role="group" aria-label="Aanbieder cloud-transcriptie" style={{ marginBottom: 12 }}>
      {(Object.keys(CLOUD_STT_PRESETS) as CloudSttProvider[]).map(id =>
        <button key={id} aria-pressed={provider === id} className={`btn btn-sm ${provider === id ? "btn-accent" : "btn-secondary"}`}
          onClick={() => selectProvider(id)}>{CLOUD_STT_PRESETS[id].label}</button>)}
    </div>
    {provider === "custom" && <SettingsField label="Adres">
      <input className="input" type="url" placeholder="https://api.example.com/v1" value={settings.cloud_stt_base_url}
        onChange={e => settings.updateSettings({ cloud_stt_base_url: e.target.value })} />
    </SettingsField>}
    <SettingsField label="Model">
      {choices.length
        ? <select className="select" aria-label="Transcriptiemodel cloud" style={{ width: "100%" }} value={settings.cloud_stt_model}
            onChange={e => settings.updateSettings({ cloud_stt_model: e.target.value })}>
            {!choices.includes(settings.cloud_stt_model) && <option value={settings.cloud_stt_model}>{cloudSttLabel(settings.cloud_stt_model, openRouterModelNames)}</option>}
            {groups.recommended.length
              ? <>
                  <optgroup label="Aanbevolen">{groups.recommended.map(option)}</optgroup>
                  {groups.other.length > 0 && <optgroup label="Overige modellen">{groups.other.map(option)}</optgroup>}
                </>
              : groups.other.map(option)}
          </select>
        : <input className="input" type="text" aria-label="Transcriptiemodel cloud" placeholder="whisper-1" value={settings.cloud_stt_model}
            onChange={e => settings.updateSettings({ cloud_stt_model: e.target.value })} />}
    </SettingsField>
    <CredentialField key={preset.credentialKey} credentialKey={preset.credentialKey} label={`${preset.label} API-sleutel`} />
    <p className="settings-desc">
      Audio gaat naar {provider === "custom" ? "het opgegeven adres" : preset.label} voor transcriptie.
      {provider === "openai" && " De sleutel is dezelfde als voor OpenAI-notulen."}
    </p>
  </div>;
}
