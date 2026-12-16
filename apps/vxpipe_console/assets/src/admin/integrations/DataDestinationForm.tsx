import { useId, useRef, useState } from "react";
import { Check, Copy, Eye, EyeOff, Plus, Trash2 } from "lucide-react";
import { Button } from "../Button";
import { DialogFooter } from "../components/ui/dialog";
import { Input } from "../components/ui/input";
import { endpoint, fieldsFor, type Change, type Field } from "./dataDestinationsApi";

export function DataDestinationForm({ busy, create, cancel }: {
  busy: boolean;
  create: (change: Change) => void;
  cancel: () => void;
}) {
  const [url, setUrl] = useState("");
  const [rows, setRows] = useState<Field[]>([{ section: "", name: "" }]);
  const [invalid, setInvalid] = useState<string>();
  const urlId = useId();
  function update(index: number, patch: Partial<Field>) {
    setRows(rows.map((row, i) => index === i ? { ...row, ...patch } : row));
  }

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
    <fieldset disabled={busy} className="grid min-w-0 gap-2">
      <legend className="mb-1 font-medium">Fields this destination can update</legend>
      <p className="mb-1 text-[var(--admin-muted)]">Include the success field. Enter names exactly as they appear in the flow editor, including any dots.</p>
      <div className="grid grid-cols-[1fr_1fr_2.25rem] gap-2 font-medium" aria-hidden="true"><span>Section</span><span>Field</span></div>
      {rows.map((row, index) => <div key={index} className="grid grid-cols-[minmax(0,1fr)_minmax(0,1fr)_2.25rem] gap-2">
        <Input aria-label={"Section " + (index + 1)} autoComplete="off" spellCheck={false} required maxLength={128} placeholder="crm_info"
          value={row.section} onChange={event => update(index, { section: event.target.value })} />
        <Input aria-label={"Field " + (index + 1)} autoComplete="off" spellCheck={false} required placeholder="acquired"
          value={row.name} onChange={event => update(index, { name: event.target.value })} />
        <Button type="button" className="px-0" variant="ghost" aria-label={"Remove field " + (index + 1)} disabled={rows.length === 1}
          onClick={() => setRows(rows.filter((_, i) => index !== i))}><Trash2 size={16} aria-hidden /></Button>
      </div>)}
      <Button type="button" className="justify-self-start" onClick={() => setRows([...rows, { section: rows.at(-1)?.section ?? "", name: "" }])}>
        <Plus size={16} aria-hidden />Add field
      </Button>
    </fieldset>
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
