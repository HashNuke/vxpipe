import { useEffect, useRef, useState } from "react";
import { WebhookError, type WebhookClient } from "./webhook-client";

export function useWebhookRegistration(client: WebhookClient | undefined, url: string) {
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const pending = useRef<AbortController | null>(null);
  useEffect(() => () => pending.current?.abort(), [client]);

  async function submit(onCreated: () => void) {
    if (!client || pending.current) return;
    const controller = new AbortController();
    pending.current = controller;
    setBusy(true);
    setError(undefined);
    try {
      await client.register(url, controller.signal);
      if (!controller.signal.aborted) onCreated();
    } catch (reason) {
      if (!controller.signal.aborted) setError(reason instanceof WebhookError ? reason.message :
        "Could not register the webhook. Reload the editor and try again.");
    } finally {
      if (!controller.signal.aborted) {
        setBusy(false);
        pending.current = null;
      }
    }
  }

  return { busy, error, submit, clearError: () => setError(undefined) };
}
