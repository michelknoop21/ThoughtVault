import { useEffect, useState } from "react";

const CREDENTIAL_CHANGED_EVENT = "credential-changed";

/** Called after every stored or deleted key, so open model lists reload. Carries the name, never the key. */
export function credentialChanged(name: string): void {
  window.dispatchEvent(new CustomEvent(CREDENTIAL_CHANGED_EVENT, { detail: name }));
}

/** Goes up whenever the credential called `name` is stored or deleted. */
export function useCredentialRevision(name: string): number {
  const [revision, setRevision] = useState(0);
  useEffect(() => {
    const changed = (event: Event) => { if ((event as CustomEvent<string>).detail === name) setRevision(r => r + 1); };
    window.addEventListener(CREDENTIAL_CHANGED_EVENT, changed);
    return () => window.removeEventListener(CREDENTIAL_CHANGED_EVENT, changed);
  }, [name]);
  return revision;
}
