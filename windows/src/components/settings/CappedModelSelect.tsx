import { useEffect, useState } from "react";
import { useCredentialRevision } from "../../services/credentialEvents";
import { hostedKeyModels, type HostedProvider } from "../../services/hostedModels";
import { modelChoices, modelLabel } from "../../services/suggestedModels";

/** Pause after the last change before a typed key is used, so a half-typed key is not sent. */
const TYPING_PAUSE_MS = 1000;

/**
 * Model picker for providers billed per token: suggested models and the ones the key may use, within the price cap.
 * `typedKey` is a key that is not stored yet; the list loads with it after a pause in typing.
 */
export function CappedModelSelect({ provider, value, label, onChange, typedKey = "" }: {
  provider: HostedProvider; value: string; label: string; onChange: (model: string) => void; typedKey?: string;
}) {
  // Without the list of the key only the suggestions would show.
  const [available, setAvailable] = useState<string[]>([]);
  const revision = useCredentialRevision(`${provider}_api_key`);
  useEffect(() => {
    setAvailable([]);
    let current = true;
    const load = () => void hostedKeyModels(provider, typedKey).then(models => { if (current) setAvailable(models); });
    // The pause also keeps a typed key from reaching another provider: switching clears the key before it ends.
    const timer = typedKey ? setTimeout(load, TYPING_PAUSE_MS) : undefined;
    if (!typedKey) load();
    return () => { current = false; clearTimeout(timer); };
  }, [provider, typedKey, revision]);
  const choices = modelChoices(provider, value, available);
  return <>
    <select className="select" aria-label={label} style={{ width: "100%" }} value={choices.includes(value) ? value : ""}
      onChange={(e) => onChange(e.target.value)}>
      {!choices.includes(value) && <option value="" disabled>{value || "Kies een model"} (boven de prijsgrens)</option>}
      {choices.map(model => <option key={model} value={model}>{modelLabel(model)}</option>)}
    </select>
    <p className="settings-desc">Aanbevolen modellen tot $3 per miljoen invoertokens en $15 per miljoen uitvoertokens. Duurdere modellen zijn niet te kiezen.</p>
  </>;
}
