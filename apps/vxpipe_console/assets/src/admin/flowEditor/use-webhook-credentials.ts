import { useEffect, useRef, useState } from "react";
import { WebhookError, type Credentials, type Verification, type WebhookAction, type WebhookClient } from "./webhook-client";

type Mode = Exclude<WebhookAction, "create">;
type View = { mode: Mode; keys: Verification } | { mode: "issued"; keys: Credentials };

export function useWebhookCredentials(client: WebhookClient | undefined, url: string, onToken: (token?: string) => void) {
  const [view, setView] = useState<View>();
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const pending = useRef<AbortController | null>(null);
  useEffect(() => () => pending.current?.abort(), [client]);

  async function submit(action: WebhookAction, onCreated?: () => void) {
    if (!client || pending.current) return;
    const controller = new AbortController();
    pending.current = controller;
    setBusy(true);
    setError(undefined);
    try {
      const keys = await client.change(action, url, controller.signal, view?.keys.version);
      if (controller.signal.aborted) return;
      if (action === "disable" || action === "rotate") onToken();
      if (!keys) setView(undefined);
      else if ("callback_token" in keys) {
        if (action === "create" && onCreated) {
          onToken(keys.callback_token);
          onCreated();
        } else setView({ mode: "issued", keys });
      } else setView({ mode: "manage", keys });
    } catch (reason) {
      if (!controller.signal.aborted) setError(reason instanceof WebhookError ? reason.message :
        "Could not confirm the credentials. Reload the editor and check the webhook before trying again.");
    } finally {
      if (!controller.signal.aborted) {
        setBusy(false);
        pending.current = null;
      }
    }
  }

  function show(next?: Mode) {
    setError(undefined);
    setView(next && view && view.mode !== "issued" ? { mode: next, keys: view.keys } : undefined);
  }

  return { busy, error, view, submit, show };
}
