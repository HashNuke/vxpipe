import { useId, useRef, useState } from "react";
import { Check, Copy, Eye, EyeOff } from "lucide-react";
import { Button } from "../Button";
import { DialogFooter } from "../components/ui/dialog";
import { Input } from "../components/ui/input";
import { fieldsFor, type Field } from "../variableFields";
import { VariableFieldRows } from "../VariableFieldRows";
import { endpoint, type Change } from "./dataDestinationsApi";

export function DataDestinationForm({ busy, create, cancel }: {
  busy: boolean;
  create: (change: Change) => void;
  cancel: () => void;
}) {
  const [url, setUrl] = useState("");
  const [rows, setRows] = useState<Field[]>([{ section: "", name: "" }]);
  const [invalid, setInvalid] = useState<string>();
  const urlId = useId();
  return <form className="grid gap-5 text-sm" noValidate onSubmit={event => {
    event.preventDefault();
    if (!endpoint(url)) return setInvalid("Enter an HTTPS URL without credentials or a fragment.");
    const fields = fieldsFor(rows);
    if (!fields) return setInvalid("Enter a section and field for every row. Each pair must be unique. Use letters, digits, hyphens or underscores for sections.");
    setInvalid(undefined);
    create({ action: "create", url, fields });
  }}>
    <div className="grid gap-1.5">
      <label className="font-medium" htmlFor={urlId}>Webhook URL</label>
      <Input id={urlId} type="url" required autoComplete="off" disabled={busy} placeholder="https://example.com/crm" value={url} onChange={event => setUrl(event.target.value)} />
      <p className="text-[var(--admin-muted)]">Use a public HTTPS endpoint. Keep secrets out of the URL.</p>
    </div>
    <VariableFieldRows busy={busy} rows={rows} setRows={setRows} sample={{ section: "crm_info", name: "acquired" }}
      legend="Fields this destination can update"
      hint="Include the success field. Enter names exactly as they appear in the flow editor, including any dots." />
    {invalid && <p role="alert" className="text-[var(--admin-red)]">{invalid}</p>}
    <DialogFooter>
      <Button type="button" disabled={busy} onClick={cancel}>Cancel</Button>
      <Button type="submit" variant="primary" disabled={busy}>{busy ? "Creating…" : "Create destination"}</Button>
    </DialogFooter>
  </form>;
}

export function IssuedSecret({ label, value, hint }: { label: string; value: string; hint: string }) {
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
      <Button variant="ghost" className="size-9 shrink-0 px-0" aria-label={(revealed ? "Hide " : "Show ") + label} onClick={() => setRevealed(!revealed)}>
        {revealed ? <EyeOff size={16} aria-hidden /> : <Eye size={16} aria-hidden />}
      </Button>
      <Button className="size-9 shrink-0 px-0" aria-label={"Copy " + label} onClick={copy}>
        {feedback === "Copied" ? <Check size={16} aria-hidden /> : <Copy size={16} aria-hidden />}
      </Button>
    </div>
    <p className="text-[var(--admin-muted)]">{hint}</p>
    {feedback && <span role="status">{feedback}</span>}
  </div>;
}
