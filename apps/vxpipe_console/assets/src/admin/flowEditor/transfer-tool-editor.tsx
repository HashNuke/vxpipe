import { useState } from "react";
import { Check, ChevronsUpDown, X } from "lucide-react";
import { Badge } from "../components/ui/badge";
import { Button } from "../components/ui/button";
import { Command, CommandEmpty, CommandGroup, CommandInput, CommandItem, CommandList } from "../components/ui/command";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";
import { agent } from "./edits";
import { isTransferDestination, setTransfer } from "./participants";
import { effectiveParticipantName } from "./participant-names";
import type { InspectorProps } from "./inspectorTypes";

export function TransferToolEditor({ document, onChange, participantKey, onClose }: InspectorProps & {
  participantKey: string; onClose: () => void;
}) {
  const saved = agent(document.flowDefinition, participantKey).transfers ?? [];
  const [selected, setSelected] = useState(saved);
  const eligible = Object.keys(document.flowDefinition.participants)
    .filter(key => key !== participantKey && isTransferDestination(document.flowDefinition, key))
    .map(key => ({ key, name: effectiveParticipantName(document.flowDefinition, key) }))
    .sort((a, b) => a.name.localeCompare(b.name) || a.key.localeCompare(b.key));
  function toggle(key: string) {
    setSelected(current => current.includes(key) ? current.filter(value => value !== key) : [...current, key]);
  }
  function save() {
    let next = document;
    for (const key of saved) if (!selected.includes(key)) next = setTransfer(next, participantKey, key, false);
    for (const key of selected) if (!saved.includes(key)) next = setTransfer(next, participantKey, key, true);
    onChange(next);
    onClose();
  }
  return <TransferToolEditorView editing={saved.length > 0} eligible={eligible}
    selected={selected.map(key => ({ key, name: effectiveParticipantName(document.flowDefinition, key) }))}
    onToggle={toggle} save={save} onClose={onClose} />;
}

type Destination = { key: string; name: string };

export function TransferToolEditorView({ editing, eligible, selected, onToggle, save, onClose }: {
  editing: boolean;
  eligible: Destination[];
  selected: Destination[];
  onToggle: (key: string) => void;
  save: () => void;
  onClose: () => void;
}) {
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState("");
  function toggle(key: string) {
    onToggle(key);
    setQuery("");
  }
  return <Dialog open onOpenChange={visible => { if (!visible) onClose(); }}>
    <DialogContent className="max-h-[90dvh] overflow-y-auto">
      <DialogHeader className="text-left"><DialogTitle>{editing ? "Edit tool" : "Add tool"}</DialogTitle><DialogDescription>platform · transfer</DialogDescription></DialogHeader>
      <section className="space-y-2">
        <h3 className="text-sm font-medium">Allowed destinations</h3>
        <Popover open={open} onOpenChange={visible => { setOpen(visible); setQuery(""); }}>
          <div className="relative flex min-h-10 items-center rounded-md border border-control-border bg-background focus-within:ring-2 focus-within:ring-ring">
            <div className="flex min-w-0 flex-wrap gap-1 py-1.5 pl-2">
              {selected.map(({ key, name }) => <Badge key={key} variant="outline" className="max-w-full bg-control pr-0.5"><span className="truncate">{name}</span>
                <Button variant="ghost" size="icon-sm" className="size-6" aria-label={`Remove destination ${name}`} onClick={() => toggle(key)}><X className="size-3" /></Button>
              </Badge>)}
              {!selected.length && <span className="text-sm text-muted-foreground">Choose agents</span>}
            </div>
            <PopoverTrigger asChild><Button variant="ghost" role="combobox" aria-expanded={open} aria-label="Allowed destinations" className="min-h-9 min-w-10 flex-1 self-stretch justify-end px-2"><ChevronsUpDown className="size-4" /></Button></PopoverTrigger>
          </div>
          <PopoverContent align="end" className="w-[min(24rem,calc(100vw-4rem))] p-0">
            <Command loop label="Agents"><CommandInput aria-label="Search agents" placeholder="Search agents…" value={query} onValueChange={setQuery} />
              <CommandList><CommandEmpty>No matching agents.</CommandEmpty><CommandGroup>
                {eligible.map(({ key, name }) => <CommandItem key={key} value={`${name} ${key}`} onSelect={() => toggle(key)}>
                  <Check className={selected.some(item => item.key === key) ? "size-4" : "invisible size-4"} />{name}
                  {selected.some(item => item.key === key) && <span className="sr-only">selected</span>}
                </CommandItem>)}
              </CommandGroup></CommandList>
            </Command>
          </PopoverContent>
        </Popover>
      </section>
      <DialogFooter><Button variant="outline" onClick={onClose}>Cancel</Button><Button disabled={!selected.length} onClick={save}>Save tool</Button></DialogFooter>
    </DialogContent>
  </Dialog>;
}
