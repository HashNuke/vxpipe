import { useId, useRef, useState } from "react";
import { Check, Copy, Eye, EyeOff } from "lucide-react";
import { Button } from "../components/ui/button";
import { Input } from "../components/ui/input";
import { DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
import type { useWebhookCredentials } from "./use-webhook-credentials";
import type { Verification } from "./webhook-client";

const operations = {
  rotate: {
    title: "Rotate callback token", confirm: "Confirm rotation",
    description: "The current token stops working immediately for every agent using this URL. Update this receiver with the new token. The tenant signing key stays the same.",
  },
  "rotate-signing": {
    title: "Rotate tenant signing key", confirm: "Confirm rotation",
    description: "This affects every webhook in this tenant. Vxpipe will sign with both keys until you retire the previous one. Update all receivers with the new public key. Callback tokens stay the same.",
  },
  "retire-previous": {
    title: "Retire previous key", confirm: "Confirm retirement",
    description: "Only the current key will sign new deliveries for every webhook in this tenant. Check that all receivers verify the new signature first.",
  },
  disable: {
    title: "Disable webhook", confirm: "Confirm disable",
    description: "This stops deliveries and revokes the callback token for every agent using this URL. Active requests lose access immediately.",
  },
};

export function WebhookCredentials({ url, state, onCreated }: {
  url: string; state: ReturnType<typeof useWebhookCredentials>; onCreated: () => void;
}) {
  const { view, busy, show, submit, error } = state;
  if (!view) return null;
  const header = (title: string) => <DialogHeader className="text-left">
    <DialogTitle>{title}</DialogTitle>
    <DialogDescription className="wrap-anywhere">{url}</DialogDescription>
  </DialogHeader>;
  if (view.mode === "issued") return <>
    {header("Webhook credentials")}
    <VerificationFields keys={view.keys} />
    <CopyField secret label="Callback token" value={view.keys.callback_token}
      hint="You can only see this token once. Save it in your receiver to send results back to Vxpipe." />
    <DialogFooter><Button type="button" onClick={() => view.created ? onCreated() : show()}>Done</Button></DialogFooter>
  </>;
  if (view.mode === "manage") {
    const signing = view.keys.public_keys.length === 2 ? "retire-previous" : "rotate-signing";
    return <>
      {header("Manage credentials")}
      <VerificationFields keys={view.keys} />
      <Button type="button" variant="outline" onClick={() => show(signing)}>{operations[signing].title}</Button>
      <div className="space-y-2 border-t pt-4">
        <p className="text-sm font-medium">This webhook only</p>
        <div className="grid gap-2 sm:grid-cols-2">
          <Button type="button" variant="outline" onClick={() => show("rotate")}>Rotate callback token</Button>
          <Button type="button" variant="outline" onClick={() => show("disable")}>Disable webhook</Button>
        </div>
      </div>
      <DialogFooter><Button type="button" variant="outline" onClick={() => show()}>Back to tool</Button></DialogFooter>
    </>;
  }
  const action = view.mode;
  return <>
    {header(operations[action].title)}
    <p className="text-sm">{operations[action].description}</p>
    {error && <p role="alert" className="text-sm text-destructive">{error}</p>}
    <DialogFooter>
      <Button type="button" disabled={busy} variant="outline" onClick={() => show("manage")}>Cancel</Button>
      <Button type="button" disabled={busy} onClick={() => void submit(action)}>{busy ? "Saving…" : operations[action].confirm}</Button>
    </DialogFooter>
  </>;
}

function VerificationFields({ keys }: { keys: Verification }) {
  const [current, previous] = keys.public_keys;
  return <>
    <p className="text-sm">Use the endpoint ID and tenant public key to verify webhook signatures.</p>
    <CopyField label="Endpoint ID" value={keys.id} />
    <CopyField key={current} label="Tenant public key" value={current} />
    {previous && <CopyField label="Previous public key" value={previous}
      hint="Vxpipe signs with both keys. Update every receiver before retiring the previous key." />}
  </>;
}

function CopyField({ label, value, hint, secret = false }: { label: string; value: string; hint?: string; secret?: boolean }) {
  const id = useId();
  const input = useRef<HTMLInputElement>(null);
  const [revealed, setRevealed] = useState(!secret);
  const [feedback, setFeedback] = useState<string>();
  async function copy() {
    try {
      await navigator.clipboard.writeText(value);
      setFeedback("Copied");
    } catch {
      setRevealed(true);
      input.current?.select();
      setFeedback("Select the value and copy it manually.");
    }
  }
  return <div className="grid min-w-0 gap-1.5 text-sm">
    <label className="font-medium" htmlFor={id}>{label}</label>
    <div className="flex min-w-0 items-center gap-1">
      <Input ref={input} id={id} type={revealed ? "text" : "password"} readOnly autoComplete="off" value={value} className="font-mono" />
      {secret && <Button type="button" variant="ghost" className="size-9 shrink-0 px-0" aria-label={(revealed ? "Hide " : "Show ") + label} onClick={() => setRevealed(!revealed)}>
        {revealed ? <EyeOff size={16} aria-hidden /> : <Eye size={16} aria-hidden />}
      </Button>}
      <Button type="button" variant="outline" className="size-9 shrink-0 px-0" aria-label={"Copy " + label} onClick={copy}>
        {feedback === "Copied" ? <Check size={16} aria-hidden /> : <Copy size={16} aria-hidden />}
      </Button>
    </div>
    {hint && <p className="text-xs text-muted-foreground">{hint}</p>}
    {feedback && <span role="status">{feedback}</span>}
  </div>;
}
