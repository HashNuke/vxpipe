import { useEffect, useRef, useState } from "react";
import { WebhookError, type Credentials, type WebhookAction, type WebhookClient } from "./webhook-client";

type View = "manage" | Exclude<WebhookAction, "create"> | { keys: Credentials; created: boolean };

export function useWebhookCredentials(client: WebhookClient | undefined, url: string) {
  const [view, setView] = useState<View>();
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const pending = useRef<AbortController | null>(null);
  useEffect(() => () => pending.current?.abort(), [client]);

  async function submit(action: WebhookAction) {
    if (!client || pending.current) return;
    const controller = new AbortController();
    pending.current = controller;
    setBusy(true);
    setError(undefined);
    try {
      const keys = await client.change(action, url, controller.signal);
      if (!controller.signal.aborted) setView(keys ? { keys, created: action === "create" } : undefined);
    } catch (reason) {
      if (!controller.signal.aborted) setError(reason instanceof WebhookError ? reason.message :
        "Could not confirm the change. Reload the editor and check the webhook before trying again.");
    } finally {
      if (!controller.signal.aborted) {
        setBusy(false);
        pending.current = null;
      }
    }
  }

  return {
    busy, error, view, submit,
    show: (next?: View) => { setError(undefined); setView(next); },
  };
}
