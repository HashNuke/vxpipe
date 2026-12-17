import { useEffect, useRef, useState } from "react";
import { Button } from "../components/ui/button";
import { WebhookCopyField } from "../WebhookCopyField";
import type { SigningKeys } from "../webhookSigning";
import { NavigationError, type NavigationApi } from "./navigationApi";

export function TenantWebhookKeys({ api, tenantKey }: { api: Pick<NavigationApi, "webhookKeys">; tenantKey: string }) {
  const [keys, setKeys] = useState<SigningKeys>();
  const [confirm, setConfirm] = useState(false);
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
  const [current, previous] = keys?.public_keys ?? [];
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
      if (!controller.signal.aborted) { setConfirm(false); setBusy(false); }
    }
  }

  return <section aria-label="Webhook signing" className="mt-8 max-w-lg space-y-3 border-t border-border pt-5 text-sm">
    <h2 className="font-semibold">Webhook signing</h2>
    {error ? <>
      <p role="status">Could not confirm the current signing keys.</p>
      <Button variant="outline" type="button" onClick={() => { setError(false); setRetry(value => value + 1); }}>Reload keys</Button>
    </> : <>
      <p className="text-muted-foreground">Use the public key and each webhook’s endpoint ID to verify deliveries from this tenant.</p>
      <WebhookCopyField key={current} label="Tenant public key" value={current!} />
      {previous && <WebhookCopyField label="Previous public key" value={previous}
        hint="Deliveries use both keys. Update every receiver before retiring the previous key." />}
      {confirm ? <div className="space-y-3 rounded-md border p-3">
        <p>{previous ? "Receivers using only the previous key will stop accepting deliveries." :
          "This changes signing for every webhook in this tenant. Both keys will work until you retire the previous key. Callback tokens stay valid."}</p>
        <div className="flex flex-wrap gap-2">
          <Button type="button" variant="outline" disabled={busy} onClick={() => setConfirm(false)}>Cancel</Button>
          <Button type="button" disabled={busy} onClick={() => void change()}>{busy ? "Updating…" : previous ? "Confirm retirement" : "Confirm rotation"}</Button>
        </div>
      </div> : <Button type="button" variant="outline" onClick={() => setConfirm(true)}>
        {previous ? "Retire previous key" : "Rotate tenant signing key"}
      </Button>}
    </>}
  </section>;
}
