import { useState } from "react";
import { Check, ChevronsUpDown } from "lucide-react";
import { Button } from "../components/ui/button";
import { Skeleton } from "../components/ui/skeleton";
import { Command, CommandEmpty, CommandGroup, CommandInput, CommandItem, CommandList } from "../components/ui/command";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";
import type { ModelDescriptor } from "../modelCatalog";
import type { SourceIssue } from "./types";
import { Field } from "./editor-fields";

type Props = { models: ModelDescriptor[]; value: string; path: string[]; issues?: SourceIssue[];
  disabled?: boolean; loading?: boolean; onChange: (id: string) => void };

export function ModelField({ models, value, loading, onChange, ...field }: Props) {
  const [open, setOpen] = useState(false);
  const selected = models.find(model => model.id === value);
  const ordered = [...models].sort((a, b) => Number(b.default) - Number(a.default));
  if (loading) return <Field label="Model" {...field}>{control =>
    <span>
      <Button {...control} type="button" variant="outline" role="combobox" disabled
        aria-label="Model" aria-busy="true" className="w-full min-w-0 justify-between font-normal">
        <Skeleton aria-hidden="true" className="h-4 w-32 max-w-full motion-reduce:animate-none" />
        <ChevronsUpDown className="size-4 shrink-0 text-muted-foreground" />
      </Button>
      <span role="status" aria-label="Loading models" className="sr-only">Loading models</span>
    </span>}</Field>;
  return <Field label="Model" {...field}>{control =>
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger asChild><Button {...control} type="button" variant="outline" role="combobox"
        aria-label="Model" aria-expanded={open} className="w-full min-w-0 justify-between font-normal"
        onKeyDown={event => { if (event.key === "ArrowDown") { event.preventDefault(); setOpen(true); } }}>
        <span className="truncate">{selected?.name ?? (value ? value + " (saved)" : "Choose provider first")}</span>
        <ChevronsUpDown className="size-4 shrink-0 text-muted-foreground" />
      </Button></PopoverTrigger>
      <PopoverContent align="start" className="w-[var(--radix-popover-trigger-width)] p-0">
        <Command label="Models" defaultValue={selected?.id}>
          <CommandInput aria-label="Search models" placeholder="Search models…" />
          <CommandList aria-label="Models">
            <CommandEmpty>No matching models.</CommandEmpty>
            <CommandGroup>{ordered.map(model =>
              <CommandItem key={model.id} value={model.id} keywords={[model.name]} aria-label={model.id === value ? model.name + " (selected)" : model.name}
                onSelect={() => { onChange(model.id); setOpen(false); }}>
                <Check aria-hidden="true" className={model.id === value ? "" : "invisible"} />
                {model.id === value && <span className="sr-only">(selected)</span>}
                <span className="min-w-0 break-words">{model.name}
                  {model.context_limit && <small className="block text-muted-foreground">{model.context_limit.toLocaleString("en")} tokens</small>}
                </span>
                {model.default && <small className="ml-auto text-muted-foreground">Recommended</small>}
              </CommandItem>)}</CommandGroup>
          </CommandList>
        </Command>
      </PopoverContent>
    </Popover>}</Field>;
}
