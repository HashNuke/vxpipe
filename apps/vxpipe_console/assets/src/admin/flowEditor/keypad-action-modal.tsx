import { useState } from "react";
import { Bot, ChevronDown, PhoneForwarded, UserRound, Braces } from "lucide-react";
import { Button } from "../components/ui/button";
import { Command, CommandEmpty, CommandGroup, CommandInput, CommandItem, CommandList } from "../components/ui/command";
import { Dialog, DialogContent, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";
import { keypadKeys, keypadOptions, targetId, type KeypadAction, type KeypadActions, type KeypadKey } from "./keypad-actions";
import type { SourceDocument } from "./types";

type Props = {
  document: SourceDocument; participantKey: string; actions: KeypadActions; editingKey?: KeypadKey;
  initialType?: KeypadAction["type"];
  onClose: () => void; onSave: (key: KeypadKey, action: KeypadAction) => void; returnFocus?: () => void;
};

const choiceStyle = "flex min-h-9 cursor-pointer items-center justify-center gap-2 rounded-md border bg-background text-sm font-medium has-checked:border-primary has-checked:bg-accent has-focus-visible:ring-2 has-focus-visible:ring-ring has-disabled:cursor-default has-disabled:bg-muted has-disabled:text-muted-foreground/60";

const targetIcons = { variable: <Braces />, agent: <Bot />, human: <UserRound /> };

export function KeypadActionModal({ document, participantKey, actions, editingKey, initialType = "variable", onClose, onSave, returnFocus }: Props) {
  const initial = editingKey && actions[editingKey];
  const [key, setKey] = useState<KeypadKey | undefined>(editingKey);
  const [type, setType] = useState<KeypadAction["type"]>(initial?.type ?? initialType);
  const [query, setQuery] = useState("");
  const [id, setId] = useState(initial && targetId(initial));
  const [open, setOpen] = useState(false);
  const { variables, transfers } = keypadOptions(document, participantKey);
  const variable = type === "variable";
  const options = variable ? variables : transfers;
  const selected = options.find(option => targetId(option.action) === id);
  const label = variable ? "Variable" : "Destination";
  const availableKey = key && (key === editingKey || !actions[key]);

  return <Dialog open onOpenChange={open => { if (!open) onClose(); }}>
    <DialogContent aria-describedby={undefined} className="flex max-h-[calc(100dvh-2rem)] flex-col gap-0 overflow-hidden rounded-md p-0"
      onCloseAutoFocus={event => { if (returnFocus) { event.preventDefault(); returnFocus(); } }}>
      <DialogHeader className="border-b p-4 pr-12 text-left"><DialogTitle>{initial ? "Edit keypad action" : "Add keypad action"}</DialogTitle></DialogHeader>
      <div className="min-h-0 space-y-5 overflow-y-auto p-4">
        <fieldset><legend className="mb-2 text-sm font-medium">Key</legend>
          <div className="grid grid-cols-6 gap-1.5">{keypadKeys.map(digit =>
            <label key={digit} className={choiceStyle + " font-mono"}>
              <input className="sr-only" type="radio" name="keypad-key" value={digit} checked={key === digit}
                disabled={!!actions[digit] && digit !== editingKey} onChange={() => setKey(digit)} />{digit}
            </label>)}</div>
        </fieldset>
        <fieldset><legend className="mb-2 text-sm font-medium">Action</legend>
          <div className="grid grid-cols-2 gap-2">{(["variable", "transfer"] as const).map(mode => {
            const Icon = mode === "variable" ? Braces : PhoneForwarded;
            return <label key={mode} className={choiceStyle}>
              <input type="radio" className="sr-only" name="keypad-action" checked={type === mode} onChange={() => {
                setType(mode); setQuery(""); setId(undefined); setOpen(false);
              }} /><Icon className="size-4" />{mode === "variable" ? "Variable" : "Transfer"}
            </label>;
          })}</div>
        </fieldset>
        <div className="space-y-2"><h3 className="text-sm font-medium">{label}</h3>
          <div className="min-h-15">
            {!options.length ? <p className="flex min-h-15 items-center rounded-md border border-dashed px-3 py-1 text-sm leading-4 text-muted-foreground">{variable
              ? "This agent can’t write any yes/no variables. Give it write access in Section permissions above."
              : "This agent has no transfer destinations. Add one in the Transfers tab."}</p>
            : <Popover open={open} onOpenChange={next => { setOpen(next); setQuery(""); }}>
              <PopoverTrigger asChild>
                <Button variant="outline" role="combobox" aria-label={selected ? `${label}: ${selected.label}` : label}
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
                      const value = targetId(option.action);
                      return <CommandItem key={value} value={value} className="min-h-9" onSelect={() => {
                        setId(value); setOpen(false);
                      }}>{targetIcons[option.kind]}<span className="min-w-0 wrap-anywhere">{option.label}</span></CommandItem>;
                    })}
                  </CommandGroup></CommandList>
                </Command>
              </PopoverContent>
            </Popover>}
            {variable && !!options.length && <p className="mt-2 text-xs text-muted-foreground">Sets to true</p>}
          </div>
        </div>
      </div>
      <DialogFooter className="flex-row justify-end border-t p-4">
        <Button variant="outline" onClick={onClose}>Cancel</Button>
        <Button disabled={!availableKey || !selected || document.readOnly} onClick={() => { if (key && selected) onSave(key, selected.action); }}>Save</Button>
      </DialogFooter>
    </DialogContent>
  </Dialog>;
}

