import { useId, useState } from "react";
import { Bot, ChevronDown, PhoneForwarded, UserRound, Braces } from "lucide-react";
import { Button } from "../components/ui/button";
import { Command, CommandEmpty, CommandGroup, CommandInput, CommandItem, CommandList } from "../components/ui/command";
import { Dialog, DialogContent, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";
import { keyAvailable, keypadKeys, keypadOptions, presserLabel, selectablePressers, targetId, type KeypadAction, type KeypadKey, type Presser } from "./keypad-actions";
import type { SourceDocument, SourceIssue } from "./types";

type Props = {
  issues?: SourceIssue[]; document: SourceDocument; participantKey: string; actions: { key: string; pressed_by: string }[]; editing?: KeypadAction;
  onClose: () => void; onSave: (action: KeypadAction) => void; returnFocus?: () => void;
};

const choiceStyle = "flex min-h-9 cursor-pointer items-center justify-center gap-2 rounded-md border bg-background text-sm font-medium has-checked:border-primary has-checked:bg-accent has-focus-visible:ring-2 has-focus-visible:ring-ring has-disabled:cursor-default has-disabled:bg-muted has-disabled:text-muted-foreground/60";

const targetIcons = { variable: <Braces />, agent: <Bot />, human: <UserRound /> };

export function KeypadActionModal({ document, participantKey, actions, editing: initial, issues = [], onClose, onSave, returnFocus }: Props) {
  const human = document.flowDefinition.participants[participantKey]?.type === "human";
  const entry = participantKey === "__entry__";
  const pressers = selectablePressers(document, participantKey);
  const [presser, setPresser] = useState<Presser>(entry ? "caller" : initial?.pressed_by ?? pressers[0] ?? "caller");
  const [key, setKey] = useState<KeypadKey | undefined>(initial?.key);
  const [type, setType] = useState<KeypadAction["type"]>(entry ? "transfer" : initial?.type ?? (human ? "transfer" : "variable"));
  const [id, setId] = useState(initial && targetId(initial));
  const { variables, transfers } = keypadOptions(document, participantKey);
  const variable = type === "variable";
  const options = variable ? variables : transfers;
  const selected = options.find(option => targetId(option.action) === id);
  const availableKey = key && keypadKeys.includes(key) && keyAvailable(actions, presser, key, initial);

  function reasons(unchanged: boolean, names: string[]) {
    return unchanged ? issues.filter(issue => names.includes(issue.path[5] ?? "")).map(issue => issue.reason).join(" ") : undefined;
  }
  return <KeypadActionModalView {...{ human, entry, pressers, presser, type, onClose, returnFocus }}
    editing={!!initial} digitValue={key} availableDigits={keypadKeys.filter(digit => keyAvailable(actions, presser, digit, initial))}
    onPresser={value => {
      setPresser(value);
      if (key && !keyAvailable(actions, value, key, initial)) setKey(undefined);
    }}
    onDigit={setKey} onType={mode => { setType(mode); setId(undefined); }}
    options={options.map(option => ({ id: targetId(option.action), label: option.label, kind: option.kind }))}
    selectedId={id} onTarget={setId} canSave={!!availableKey && !!selected && pressers.includes(presser) && !document.readOnly}
    onSave={() => { if (key && selected) onSave({ ...selected.action, key, pressed_by: presser }); }}
    actionError={reasons(type === initial?.type, ["type"])}
    targetError={reasons(!!initial && type === initial.type && id === targetId(initial), ["participant", "section", "path"])} />;
}

export function KeypadActionModalView({ human, entry, editing, pressers, presser, onPresser, digitValue, availableDigits,
  onDigit, type, onType, options, selectedId, onTarget, canSave, onSave, onClose, returnFocus, actionError, targetError }: {
  human: boolean;
  entry: boolean;
  editing: boolean;
  pressers: Presser[];
  presser: Presser;
  onPresser: (value: Presser) => void;
  digitValue?: KeypadKey;
  availableDigits: KeypadKey[];
  onDigit: (key: KeypadKey) => void;
  type: KeypadAction["type"];
  onType: (type: KeypadAction["type"]) => void;
  options: { id: string; label: string; kind: keyof typeof targetIcons }[];
  selectedId?: string;
  onTarget: (id: string) => void;
  canSave: boolean;
  onSave: () => void;
  onClose: () => void;
  returnFocus?: () => void;
  actionError?: string;
  targetError?: string;
}) {
  const [query, setQuery] = useState("");
  const [open, setOpen] = useState(false);
  const transferOnly = human || entry;
  const variable = type === "variable";
  const label = variable ? "Variable" : transferOnly ? "Transfer destination" : "Destination";
  const selected = options.find(option => option.id === selectedId);
  const issueId = useId();
  function fieldIssue(field: string, reason?: string) {
    const id = reason ? issueId + field : undefined;
    return { id, message: id && <p id={id} className="mt-2 text-xs text-destructive">{reason}</p> };
  }
  const actionIssue = fieldIssue("action", actionError);
  const targetIssue = fieldIssue("target", targetError);
  return <Dialog open onOpenChange={open => { if (!open) onClose(); }}>
    <DialogContent aria-describedby={undefined} className="flex max-h-[calc(100dvh-2rem)] flex-col gap-0 overflow-hidden rounded-md p-0"
      onCloseAutoFocus={event => { if (returnFocus) { event.preventDefault(); returnFocus(); } }}>
      <DialogHeader className="border-b p-4 pr-12 text-left"><DialogTitle>{editing ? "Edit keypad action" : "Add keypad action"}</DialogTitle></DialogHeader>
      <div className="min-h-0 space-y-5 overflow-y-auto p-4">
        {(pressers.length > 1 || !pressers.includes(presser)) && <fieldset><legend className="mb-2 text-sm font-medium">Pressed by</legend>
          <div className="grid grid-cols-2 gap-2">{pressers.map(value =>
            <label key={value} className={choiceStyle}>
              <input type="radio" className="sr-only" name="keypad-presser" checked={presser === value} onChange={() => onPresser(value)} />{presserLabel(value)}
            </label>)}</div>
        </fieldset>}
        <fieldset><legend className="mb-2 text-sm font-medium">Key</legend>
          <div className="grid grid-cols-6 gap-1.5">{keypadKeys.map(digit =>
            <label key={digit} className={choiceStyle + " font-mono"}>
              <input className="sr-only" type="radio" name="keypad-key" value={digit} checked={digitValue === digit}
                disabled={!availableDigits.includes(digit)} onChange={() => onDigit(digit)} />{digit}
            </label>)}</div>
        </fieldset>
        {(!transferOnly || type !== "transfer") && <fieldset aria-describedby={actionIssue.id}><legend className="mb-2 text-sm font-medium">Action</legend>
          <div className="grid grid-cols-2 gap-2">{(["variable", "transfer"] as const).map(mode => {
            const Icon = mode === "variable" ? Braces : PhoneForwarded;
            return <label key={mode} className={choiceStyle}>
              <input type="radio" className="sr-only" name="keypad-action" disabled={human && mode !== "transfer"} checked={type === mode} onChange={() => {
                onType(mode); setQuery(""); setOpen(false);
              }} /><Icon className="size-4" />{mode === "variable" ? "Variable" : "Transfer"}
            </label>;
          })}</div>
          {actionIssue.message}
        </fieldset>}
        <div className="space-y-2"><h3 className="text-sm font-medium">{label}</h3>
          <div className="min-h-15">
            {!options.length ? <p className="flex min-h-15 items-center rounded-md border border-dashed px-3 py-1 text-sm leading-4 text-muted-foreground">{variable
              ? "This agent can’t write any boolean variables. Give it write access in Section permissions above."
              : entry ? "Add an agent or a human with transfer admission to choose a destination."
              : human ? "Add an agent to the flow to choose a transfer destination."
              : "This agent has no transfer destinations. Add one in the Transfers tab."}</p>
            : <Popover open={open} onOpenChange={next => { setOpen(next); setQuery(""); }}>
              <PopoverTrigger asChild>
                <Button variant="outline" role="combobox" aria-describedby={targetIssue.id} aria-invalid={!!targetIssue.id} aria-label={selected ? `${label}: ${selected.label}` : label}
                  className="h-9 w-full justify-start text-left">
                  {selected && targetIcons[selected.kind]}
                  {selected ? <span className="truncate">{selected.label}</span>
                    : <span className="text-muted-foreground">{variable ? "Choose a variable" : "Choose a destination"}</span>}
                  <ChevronDown className="ml-auto text-muted-foreground" />
                </Button>
              </PopoverTrigger>
              <PopoverContent align="start" aria-label={label} className="w-(--radix-popover-trigger-width) p-0">
                <Command label={variable ? "Search variables" : "Search destinations"} shouldFilter={false}>
                  <CommandInput value={query} onValueChange={setQuery} placeholder={variable ? "Search variables" : "Search destinations"} />
                  <CommandList className="max-h-40"><CommandEmpty>No matches. Try another search.</CommandEmpty><CommandGroup>
                    {options.filter(option => option.label.toLowerCase().includes(query.trim().toLowerCase())).map(option => {
                      const value = option.id;
                      return <CommandItem key={value} value={value} className="min-h-9" onSelect={() => {
                        onTarget(value); setOpen(false);
                      }}>{targetIcons[option.kind]}<span className="min-w-0 wrap-anywhere">{option.label}</span></CommandItem>;
                    })}
                  </CommandGroup></CommandList>
                </Command>
              </PopoverContent>
            </Popover>}
            {targetIssue.message}
            {variable && !!options.length && <p className="mt-2 text-xs text-muted-foreground">Sets to true</p>}
          </div>
        </div>
      </div>
      <DialogFooter className="flex-row justify-end border-t p-4">
        <Button variant="outline" onClick={onClose}>Cancel</Button>
        <Button disabled={!canSave} onClick={onSave}>Save</Button>
      </DialogFooter>
    </DialogContent>
  </Dialog>;
}

