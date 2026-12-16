import { Plus, Trash2 } from "lucide-react";
import { Button } from "./Button";
import { Input } from "./components/ui/input";
import type { Field } from "./variableFields";

export function VariableFieldRows({ busy, rows, setRows, legend, hint, sample }: {
  busy: boolean;
  rows: Field[];
  setRows: (rows: Field[]) => void;
  legend: string;
  hint: string;
  sample: Field;
}) {
  function update(index: number, patch: Partial<Field>) {
    setRows(rows.map((row, i) => index === i ? { ...row, ...patch } : row));
  }

  return (
    <fieldset disabled={busy} className="grid min-w-0 gap-2">
      <legend className="mb-1 font-medium">{legend}</legend>
      <p className="mb-1 text-[var(--admin-muted)]">{hint}</p>
      <div className="grid grid-cols-[1fr_1fr_2.25rem] gap-2 font-medium" aria-hidden="true"><span>Section</span><span>Field</span></div>
      {rows.map((row, index) => <div key={index} className="grid grid-cols-[minmax(0,1fr)_minmax(0,1fr)_2.25rem] gap-2">
        <Input aria-label={"Section " + (index + 1)} autoComplete="off" spellCheck={false} required maxLength={128} placeholder={sample.section}
          value={row.section} onChange={event => update(index, { section: event.target.value })} />
        <Input aria-label={"Field " + (index + 1)} autoComplete="off" spellCheck={false} required placeholder={sample.name}
          value={row.name} onChange={event => update(index, { name: event.target.value })} />
        <Button type="button" className="px-0" variant="ghost" aria-label={"Remove field " + (index + 1)} disabled={rows.length === 1}
          onClick={() => setRows(rows.filter((_, i) => index !== i))}><Trash2 size={16} aria-hidden /></Button>
      </div>)}
      <Button type="button" className="justify-self-start" onClick={() => setRows([...rows, { section: rows.at(-1)?.section ?? "", name: "" }])}>
        <Plus size={16} aria-hidden />Add field
      </Button>
    </fieldset>
  );
}
