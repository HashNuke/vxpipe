import { useId, useRef, useState } from "react";
import { Check, Copy } from "lucide-react";
import { Button } from "./components/ui/button";
import { Input } from "./components/ui/input";

export function WebhookCopyField({ label, value, hint }: { label: string; value: string; hint?: string }) {
  const id = useId();
  const input = useRef<HTMLInputElement>(null);
  const [feedback, setFeedback] = useState<string>();
  async function copy() {
    try {
      await navigator.clipboard.writeText(value);
      setFeedback("Copied");
    } catch {
      input.current?.select();
      setFeedback("Select the value and copy it manually.");
    }
  }
  return <div className="grid min-w-0 gap-1.5 text-sm">
    <label className="font-medium" htmlFor={id}>{label}</label>
    <div className="flex min-w-0 items-center gap-1">
      <Input ref={input} id={id} type="text" readOnly autoComplete="off" value={value} className="font-mono" />
      <Button type="button" variant="outline" className="size-9 shrink-0 px-0" aria-label={"Copy " + label} onClick={copy}>
        {feedback === "Copied" ? <Check size={16} aria-hidden /> : <Copy size={16} aria-hidden />}
      </Button>
    </div>
    {hint && <p className="text-xs text-muted-foreground">{hint}</p>}
    {feedback && <span role="status">{feedback}</span>}
  </div>;
}
