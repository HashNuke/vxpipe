import { effectiveParticipantName } from "./participant-names";
import { useId, useState } from "react";
import { useKeepInspectorMounted } from "./inspector-viewport";
import type { InspectorProps } from "./inspectorTypes";
import { validWebhookUrl, type WebhookClient } from "./webhook-client";
import { useWebhookRegistration } from "./use-webhook-registration";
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
const defaults = { url: "", field: "", timeout: "120", retries: "1", automatic: true, transfers: [] as string[] };
type Settings = typeof defaults;
const hint = "text-xs leading-5 text-muted-foreground";

export function DataRequestEditor({ document, participantKey, onChange, onClose, webhooks }: InspectorProps & {
  participantKey: string; onClose: () => void; webhooks?: WebhookClient;
}) {
  useKeepInspectorMounted();
  const owner = agent(document.flowDefinition, participantKey);
  const existing = owner.tools?.data_request;
  const saved = existing?.settings;
  const [draft, setDraft] = useState<Settings>(() => saved ? {
    url: saved.url, field: fieldLabel(saved), timeout: String(saved.timeout_seconds ?? 120), retries: String(saved.retry_limit ?? 1),
    automatic: saved.retry_mode === "automatic", transfers: names(saved.protected_transfers),
  } : defaults);
  const registration = useWebhookRegistration(webhooks, draft.url);
  const known = webhooks?.has(draft.url);
  const validUrl = validWebhookUrl(draft.url);
  const readable = Object.entries(document.flowDefinition.call_variables?.sections ?? {}).filter(([section]) =>
    names(owner.variable_permissions?.[section]).includes("read"));
  const taken = new Set(Object.entries(document.flowDefinition.participants).flatMap(([key, participant]) =>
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
  const writable = selected && Object.values(document.flowDefinition.participants).some(participant =>
    participant.type === "agent" && names(participant.variable_permissions?.[selected.section]).includes("write"));
  const destinations = owner.transfers ?? [];
  const choices = [...new Set([...destinations, ...draft.transfers])];
  const stale = draft.transfers.some(value => !destinations.includes(value));
  const valid = webhooks && validUrl && !registration.busy && !stale && selected && !writable && Number.isSafeInteger(Number(draft.timeout))
    && Number(draft.timeout) > 0 && draft.retries !== "" && Number.isSafeInteger(Number(draft.retries)) && Number(draft.retries) >= 0;

  function save() {
    if (!valid || !selected) return;
    onChange(setTool(document, participantKey, existing ? "data_request" : undefined, "data_request", {
      type: "platform", tool: "data_request", conversation_mode: "non_blocking",
      settings: { url: draft.url, success_field: selected, timeout_seconds: Number(draft.timeout), retry_limit: Number(draft.retries),
        ...(draft.automatic && { retry_mode: "automatic" as const }),
        protected_transfers: draft.transfers,
        // Keep protections from older flows when editing unrelated settings.
        ...(saved?.evidence_sections?.length && { evidence_sections: saved.evidence_sections }),
        ...(saved?.protected_tools?.length && { protected_tools: saved.protected_tools }) },
    }));
    onClose();
  }

  function submit() {
    if (!valid) return;
    if (known) save();
    else void registration.submit(save);
  }

  return <DataRequestEditorView {...{ draft, stale, validUrl, onClose, submit }} saved={!!saved}
    busy={registration.busy} error={registration.error} webhooks={!!webhooks} valid={!!valid} writable={!!writable}
    fields={fields.map(item => fieldLabel({ success_field: item }))} readable={readable.map(([key]) => key)}
    choices={choices.map(value => ({ value, label: effectiveParticipantName(document.flowDefinition, value), unavailable: !destinations.includes(value) }))}
    onUrl={url => { registration.clearError(); setDraft({ ...draft, url }); }}
    onField={field => setDraft({ ...draft, field })}
    onTimeout={timeout => setDraft({ ...draft, timeout })}
    onRetries={retries => setDraft({ ...draft, retries })}
    onAutomatic={automatic => setDraft({ ...draft, automatic })}
    onTransfer={(value, checked) => setDraft({ ...draft,
      transfers: checked ? [...draft.transfers, value] : draft.transfers.filter(item => item !== value),
    })} />;
}

export function DataRequestEditorView({ draft, stale, validUrl, onClose, submit, saved, busy, error, webhooks,
  valid, writable, fields, readable, choices, onUrl, onField, onTimeout, onRetries, onAutomatic, onTransfer }: {
  draft: Settings;
  stale: boolean;
  validUrl: boolean;
  onClose: () => void;
  submit: () => void;
  saved: boolean;
  busy: boolean;
  error?: string;
  webhooks: boolean;
  valid: boolean;
  writable: boolean;
  fields: string[];
  readable: string[];
  choices: { value: string; label: string; unavailable: boolean }[];
  onUrl: (url: string) => void;
  onField: (field: string) => void;
  onTimeout: (timeout: string) => void;
  onRetries: (retries: string) => void;
  onAutomatic: (automatic: boolean) => void;
  onTransfer: (value: string, checked: boolean) => void;
}) {
  const [open, setOpen] = useState(false);
  const retryHint = useId();
  const canRetry = Number(draft.retries) > 0;
  return <Dialog open onOpenChange={visible => { if (!visible && !busy) onClose(); }}>
    <DialogContent className="block overflow-hidden p-0" showCloseButton={!busy}>
    <form className="flex max-h-[90dvh] min-w-0 flex-col" onSubmit={event => {
      event.preventDefault();
      submit();
    }}>
    <DialogHeader className="shrink-0 border-b p-4 text-left sm:px-6">
      <DialogTitle>{saved ? "Edit tool" : "Add tool"}</DialogTitle>
      <DialogDescription>platform · data_request</DialogDescription>
    </DialogHeader>
    <div className="min-h-0 overflow-y-auto overscroll-contain p-4 sm:p-6">
    <fieldset disabled={busy} className="min-w-0 space-y-3 sm:space-y-4">
    <div className="space-y-1">
      <label className="block font-medium">Webhook URL (required)
        <Input type="url" required autoComplete="off" maxLength={2048} className="mt-1.5 font-normal"
          placeholder="https://example.com/webhook" value={draft.url} aria-invalid={!!draft.url && !validUrl}
          onChange={event => onUrl(event.target.value)} />
      </label>
      {!webhooks ? <p role="alert" className="text-destructive">Webhook setup is unavailable.</p> :
        draft.url && !validUrl ? <p role="alert" className="text-destructive">Enter an HTTPS URL without credentials or a fragment.</p> :
        <p className={hint}>Each webhook includes a temporary token to respond to that request.</p>}
      {error && <p role="alert" className="text-destructive">{error}</p>}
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
              {fields.map(field => <CommandItem key={field} value={field} onSelect={() => { onField(field); setOpen(false); }}>
                <Check className={draft.field === field ? "size-4" : "invisible size-4"} />{field}
              </CommandItem>)}
            </CommandList>
          </Command>
        </PopoverContent>
      </Popover>
      {writable && <p role="alert" className="text-destructive">Choose a section that no agent can write. Change section permissions in Data.</p>}
    </div>
    <div className="space-y-2">
      <div className="grid grid-cols-2 gap-3">
        <label className="font-medium">Timeout (seconds)
          <Input className="mt-1.5 font-normal" required type="number" min={1} value={draft.timeout} onChange={event => onTimeout(event.target.value)} />
        </label>
        <label className="font-medium">Retry limit
          <Input className="mt-1.5 font-normal" required type="number" min={0} value={draft.retries} onChange={event => onRetries(event.target.value)} />
        </label>
      </div>
      <div className="space-y-1">
        <label className="flex items-center gap-2 font-medium has-disabled:text-muted-foreground">
          <input type="checkbox" checked={canRetry && draft.automatic} disabled={!canRetry}
            aria-describedby={retryHint} onChange={event => onAutomatic(event.target.checked)} />
          Retry automatically after a timeout
        </label>
        <p id={retryHint} className={hint}>{!canRetry
          ? "No retries. Increase the retry limit to allow another attempt."
          : draft.automatic
            ? "The agent tells the caller before each retry. If the caller speaks during the notice or in the next second, the retry is canceled."
            : "The agent decides whether to try again, up to the retry limit."}</p>
      </div>
    </div>
    {choices.length > 0 && <fieldset className="space-y-1">
      <legend className="font-medium">Require success before transfer</legend>
      <p className={hint}>Only transfers from this agent to the selected destinations require this request to succeed.</p>
      {choices.map(({ value, label, unavailable }) => <label key={value} className="flex items-center gap-2 wrap-anywhere">
        <input type="checkbox" checked={draft.transfers.includes(value)} onChange={event => onTransfer(value, event.target.checked)} />{label}{unavailable && " (unavailable)"}
      </label>)}
      {stale && <p role="alert" className="text-destructive">Clear unavailable transfer destinations.</p>}
    </fieldset>}
    <div className={hint}>
      <p>The webhook receives call and flow identifiers, caller details, visible caller messages and the variable sections this agent can read.</p>
      {readable.length > 0 && <ul className="mt-1 flex flex-wrap gap-2">
        {readable.map(key => <li key={key} className="rounded bg-muted px-1.5 font-mono wrap-anywhere">{key}</li>)}
      </ul>}
    </div>
    </fieldset>
    </div>
    <DialogFooter className="shrink-0 flex-row justify-end border-t p-4 sm:px-6">
      <Button type="button" disabled={busy} variant="outline" onClick={onClose}>Cancel</Button>
      <Button type="submit" disabled={!valid}>{busy ? "Saving…" : "Save tool"}</Button>
    </DialogFooter>
    </form>
    </DialogContent>
  </Dialog>;
}
