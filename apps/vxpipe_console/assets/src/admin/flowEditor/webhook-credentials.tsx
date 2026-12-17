import { useId, useRef, useState } from "react";
import { Check, Copy, Eye, EyeOff } from "lucide-react";
import { Button } from "../components/ui/button";
import { Input } from "../components/ui/input";
import { DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
import type { useWebhookCredentials } from "./use-webhook-credentials";

const operations = {
  rotate: {
    title: "Rotate credentials", confirm: "Confirm rotation",
    description: "The current callback token stops working immediately. Update the receiver with both new credentials. Vxpipe also signs with the previous key until you retire it or rotate again.",
  },
  "retire-previous": {
    title: "Retire previous key", confirm: "Confirm retirement",
    description: "Only the current key will sign new deliveries. Check that the receiver verifies the new signature first.",
  },
  disable: {
    title: "Disable webhook", confirm: "Confirm disable",
    description: "This revokes both credentials for every agent using this URL. Active requests lose access immediately.",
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
  if (typeof view === "object") return <>
    {header("Webhook credentials")}
    <p className="text-sm">Save both values in your receiver now. You can only see them once.</p>
    <IssuedSecret label="Signing key" value={view.keys.signing_key} hint="Verify incoming webhooks with this key." />
    <IssuedSecret label="Callback token" value={view.keys.callback_token} hint="Send the result back to Vxpipe with this token." />
    <DialogFooter><Button type="button" onClick={() => view.created ? onCreated() : show()}>Done</Button></DialogFooter>
  </>;
  if (view === "manage") return <>
    {header("Manage credentials")}
    <p className="text-sm">These changes affect every agent using this webhook in the tenant.</p>
    <div className="grid gap-2">{(Object.keys(operations) as (keyof typeof operations)[]).map(action =>
      <Button key={action} type="button" variant="outline" onClick={() => show(action)}>{operations[action].title}</Button>)}</div>
    <DialogFooter><Button type="button" variant="outline" onClick={() => show()}>Back to tool</Button></DialogFooter>
  </>;
  return <>
    {header(operations[view].title)}
    <p className="text-sm">{operations[view].description}</p>
    {error && <p role="alert" className="text-sm text-destructive">{error}</p>}
    <DialogFooter>
      <Button type="button" disabled={busy} variant="outline" onClick={() => show("manage")}>Cancel</Button>
      <Button type="button" disabled={busy} onClick={() => void submit(view)}>{busy ? "Saving…" : operations[view].confirm}</Button>
    </DialogFooter>
  </>;
}

function IssuedSecret({ label, value, hint }: { label: string; value: string; hint: string }) {
  const id = useId();
  const input = useRef<HTMLInputElement>(null);
  const [revealed, setRevealed] = useState(false);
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
  return <div className="grid gap-1.5 text-sm">
    <label className="font-medium" htmlFor={id}>{label}</label>
    <div className="flex items-center gap-1">
      <Input ref={input} id={id} type={revealed ? "text" : "password"} readOnly autoComplete="off" value={value} className="font-mono" />
      <Button type="button" variant="ghost" className="size-9 shrink-0 px-0" aria-label={(revealed ? "Hide " : "Show ") + label} onClick={() => setRevealed(!revealed)}>
        {revealed ? <EyeOff size={16} aria-hidden /> : <Eye size={16} aria-hidden />}
      </Button>
      <Button type="button" variant="outline" className="size-9 shrink-0 px-0" aria-label={"Copy " + label} onClick={copy}>
        {feedback === "Copied" ? <Check size={16} aria-hidden /> : <Copy size={16} aria-hidden />}
      </Button>
    </div>
    <p className="text-muted-foreground">{hint}</p>
    {feedback && <span role="status">{feedback}</span>}
  </div>;
}
