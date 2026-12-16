import { useState } from "react";
import type { InspectorProps, DataDestination } from "./inspectorTypes";
import { Check, ChevronsUpDown } from "lucide-react";
import { Button } from "../components/ui/button";
import { Input } from "../components/ui/input";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
import { Command, CommandEmpty, CommandInput, CommandItem, CommandList } from "../components/ui/command";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";
import { agent } from "./edits";
import { setTool, fieldLabel } from "./tool-edits";
import { booleanPaths } from "./keypad-actions";
const names = (value: unknown) => Array.isArray(value) ? value.filter((name): name is string => typeof name === "string") : [];
const defaults = { url: "", field: "", timeout: "120", retries: "1", approved: false, evidence: [] as string[], transfers: [] as string[], tools: [] as string[] };
type Settings = typeof defaults;
const selectStyle = "mt-1.5 h-9 w-full rounded-md border border-control-border bg-background px-2 font-normal";
const hint = "text-xs leading-5 text-muted-foreground";

export function DataRequestEditor({ document, participantKey, onChange, onClose, destinations }: InspectorProps & {
  participantKey: string; onClose: () => void; destinations: DataDestination[];
}) {
  const owner = agent(document.source, participantKey);
  const existing = owner.tools?.data_request;
  const saved = existing?.settings;
  const [draft, setDraft] = useState<Settings>(() => saved ? {
    url: saved.url, field: fieldLabel(saved), timeout: String(saved.timeout_seconds ?? 120), retries: String(saved.retry_limit ?? 1),
    approved: saved.export_approved, evidence: names(saved.evidence_sections), transfers: names(saved.protected_transfers), tools: names(saved.protected_tools),
  } : defaults);
  const [open, setOpen] = useState(false);
  const available = destinations.length > 0;
  const destination = destinations.find(item => item.url === draft.url);
  const readable = Object.entries(document.source.call_variables?.sections ?? {}).filter(([section]) =>
    names(owner.variable_permissions?.[section]).includes("read"));
  const taken = new Set(Object.entries(document.source.participants).flatMap(([key, participant]) =>
    key !== participantKey && participant.type === "agent" ? [fieldLabel(participant.tools?.data_request?.settings)] : []));
  const fields = readable.flatMap(([section, { schema }]) =>
    booleanPaths(schema, []).flatMap(path => {
      const [variable] = path;
      if (path.length !== 1 || !variable || taken.has(section + "." + variable)) return [];
      const node = schema.properties?.[variable];
      if (!node || (node.enum && (!node.enum.includes(true) || !node.enum.includes(false)))) return [];
      if (node.nullable === false && (!Array.isArray(node.type) || !node.type.includes("null") || (node.enum && !node.enum.includes(null)))) return [];
      return [{ section, variable }];
    }));
  const selected = fields.find(field => fieldLabel({ success_field: field }) === draft.field);
  const writable = selected && Object.values(document.source.participants).some(participant =>
    participant.type === "agent" && names(participant.variable_permissions?.[selected.section]).includes("write"));
  const allowed = selected && names(destination?.fields[selected.section]).includes(selected.variable);
  const options = {
    evidence: readable.map(([key]) => key), transfers: owner.transfers ?? [],
    tools: Object.keys(owner.tools ?? {}).filter(name => name !== "data_request"),
  };
  const stale = (["evidence", "transfers", "tools"] as const).some(key => draft[key].some(value => !options[key].includes(value)));
  const valid = !stale && selected && allowed && !writable && draft.approved && Number.isSafeInteger(Number(draft.timeout))
    && Number(draft.timeout) > 0 && draft.retries !== "" && Number.isSafeInteger(Number(draft.retries)) && Number(draft.retries) >= 0;

  function choices(label: string, key: keyof typeof options) {
    const values = [...new Set([...options[key], ...draft[key]])];
    if (!values.length) return null;
    return <fieldset className="space-y-1"><legend className="font-medium">{label}</legend>
      {values.map(value => <label key={value} className="flex items-center gap-2">
        <input type="checkbox" checked={draft[key].includes(value)} onChange={event => setDraft({ ...draft,
          [key]: event.target.checked ? [...draft[key], value] : draft[key].filter(item => item !== value),
        })} />{value}{!options[key].includes(value) && " (unavailable)"}
      </label>)}
    </fieldset>;
  }

  return <Dialog open onOpenChange={visible => { if (!visible) onClose(); }}>
    <DialogContent className="max-h-[90dvh] overflow-y-auto">
    <form className="space-y-4 text-sm" onSubmit={event => {
      event.preventDefault();
      if (!valid || !selected) return;
      onChange(setTool(document, participantKey, existing ? "data_request" : undefined, "data_request", {
        type: "platform", tool: "data_request", conversation_mode: "non_blocking",
        settings: { url: draft.url, success_field: selected, timeout_seconds: Number(draft.timeout), retry_limit: Number(draft.retries),
          export_approved: true, evidence_sections: draft.evidence, protected_transfers: draft.transfers, protected_tools: draft.tools },
      }));
      onClose();
    }}>
    <DialogHeader className="text-left">
      <DialogTitle>{saved ? "Edit tool" : "Add tool"}</DialogTitle>
      <DialogDescription>platform · data_request</DialogDescription>
    </DialogHeader>
    <div className="space-y-1">
      <label className="block font-medium">Webhook URL (required)
        <select required disabled={!available} className={selectStyle} value={draft.url}
          onChange={event => setDraft({ ...draft, url: event.target.value, approved: false, field: "" })}>
          <option value="">Choose an approved URL</option>
          {available && destinations.map(({ url }) => <option key={url}>{url}</option>)}
        </select>
      </label>
      {!available && <p role="alert" className="text-destructive">Ask an admin to add an approved HTTPS URL.</p>}
    </div>
    <div className="space-y-1">
      <label className="block font-medium" id="success-label">Success field (required)</label>
      <p id="success-scope" className={hint}>Search only includes boolean fields in variable sections this agent can access.</p>
      <Popover open={open} onOpenChange={setOpen}>
        <PopoverTrigger asChild>
          <Button type="button" variant="outline" role="combobox" aria-expanded={open} aria-labelledby="success-label"
            aria-describedby="success-scope" aria-required="true" className="w-full justify-between font-normal">
            <span className="truncate">{draft.field || "Choose a boolean variable"}</span><ChevronsUpDown className="size-4" />
          </Button>
        </PopoverTrigger>
        <PopoverContent align="start" className="w-[var(--radix-popover-trigger-width)] p-0">
          <Command>
            <CommandInput aria-label="Search boolean variables" placeholder="Search boolean variables…" />
            <CommandList className="max-h-48">
              <CommandEmpty>{fields.length ? "No matching boolean variables." : "No boolean variables available. Check section access in Data."}</CommandEmpty>
              {fields.map(item => fieldLabel({ success_field: item })).map(field => <CommandItem key={field} value={field} onSelect={() => { setDraft({ ...draft, field }); setOpen(false); }}>
                <Check className={draft.field === field ? "size-4" : "invisible size-4"} />{field}
              </CommandItem>)}
            </CommandList>
          </Command>
        </PopoverContent>
      </Popover>
      {writable && <p role="alert" className="text-destructive">Choose a section that no agent can write. Change section permissions in Data.</p>}
      {selected && destination && !allowed && <p role="alert" className="text-destructive">This destination cannot update the selected field.</p>}
    </div>
    <div className="space-y-2">
      <div className="grid grid-cols-2 gap-3">
        <label className="font-medium">Timeout (seconds)
          <Input className="mt-1.5 font-normal" required type="number" min={1} value={draft.timeout} onChange={event => setDraft({ ...draft, timeout: event.target.value })} />
        </label>
        <label className="font-medium">Retry limit
          <Input className="mt-1.5 font-normal" required type="number" min={0} value={draft.retries} onChange={event => setDraft({ ...draft, retries: event.target.value })} />
        </label>
      </div>
      <p className={hint}>The agent can retry after the timeout. Set 0 to disable retries.</p>
    </div>
    {stale && <p role="alert" className="text-destructive">Clear unavailable selections under Protected actions.</p>}
    <details className="space-y-2">
      <summary className="cursor-pointer font-medium">Protected actions</summary>
      {choices("Identity evidence", "evidence")}
      {choices("Require success before transfer", "transfers")}
      {choices("Require success before use", "tools")}
    </details>
    <div className="space-y-2 rounded-md border p-3">
      <p className="font-medium">Data sent to this destination</p>
      <p className={hint}>Call and flow identifiers, caller details, visible caller messages and all readable variables. Audio is excluded.</p>
      {readable.map(([key, { schema }]) => <p key={key} className={hint + " wrap-anywhere"}>{key} · {Object.keys(schema.properties ?? {}).join(", ") || "All fields"}</p>)}
      <label className="flex items-center gap-2"><input type="checkbox" checked={draft.approved} onChange={event => setDraft({ ...draft, approved: event.target.checked })} />Approve sharing this data</label>
    </div>
    <DialogFooter className="flex-row justify-end">
      <Button type="button" variant="outline" onClick={onClose}>Cancel</Button>
      <Button type="submit" disabled={!valid}>Save tool</Button>
    </DialogFooter>
    </form>
    </DialogContent>
  </Dialog>;
}
