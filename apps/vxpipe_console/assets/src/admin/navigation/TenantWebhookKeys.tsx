import { useEffect, useRef, useState } from "react";
import { TenantWebhookKeysView } from "./TenantWebhookKeysView";
import type { SigningKeys } from "../webhookSigning";
import { NavigationError, type NavigationApi } from "./navigationApi";

export function TenantWebhookKeys({ api, tenantKey }: { api: Pick<NavigationApi, "webhookKeys">; tenantKey: string }) {
  const [keys, setKeys] = useState<SigningKeys>();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(false);
  const [retry, setRetry] = useState(0);
  const pending = useRef<AbortController | null>(null);

  useEffect(() => {
    const controller = new AbortController();
    api.webhookKeys(tenantKey, controller.signal).then(result => {
      if (!controller.signal.aborted) setKeys(result);
    }).catch(reason => {
      if (!controller.signal.aborted && !(reason instanceof NavigationError && reason.status === 403)) setError(true);
    });
    return () => { controller.abort(); pending.current?.abort(); };
  }, [api, tenantKey, retry]);

  if (!keys && !error) return null;
  const previous = keys?.public_keys[1];
  async function change() {
    if (!keys || pending.current) return;
    const controller = new AbortController();
    pending.current = controller;
    setBusy(true);
    try {
      const result = await api.webhookKeys(tenantKey, controller.signal, {
        action: previous ? "retire-previous" : "rotate", version: keys.version,
      });
      if (!controller.signal.aborted) setKeys(result);
    } catch {
      if (!controller.signal.aborted) { setKeys(undefined); setError(true); }
    } finally {
      pending.current = null;
      if (!controller.signal.aborted) setBusy(false);
    }
  }

  if (!keys) return <TenantWebhookKeysView onRetry={() => { setError(false); setRetry(value => value + 1); }} />;
  return <TenantWebhookKeysView key={keys.version} current={keys.public_keys[0]} previous={previous} busy={busy} onConfirm={change} />;
}
