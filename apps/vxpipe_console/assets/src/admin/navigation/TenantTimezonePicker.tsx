import { useCallback, useState } from "react";
import { getTimeZones } from "@vvo/tzdb";
import { Check, ChevronsUpDown } from "lucide-react";
import { Button } from "../components/ui/button";
import { Command, CommandEmpty, CommandInput, CommandItem, CommandList } from "../components/ui/command";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";

function timezoneLabel(offset: string, name?: string) {
  const prefix = `GMT ${offset}`;
  return name && !/^GMT(?:[+-][\d:]+)?$/.test(name) ? `${prefix} ${name}` : prefix;
}

function timezoneOptions(current: string) {
  const now = new Date();
  const options = getTimeZones({ includeUtc: true, includeGmtOffsets: true, date: now }).map(zone => {
    const value = zone.name === "Etc/UTC" ? "UTC" : zone.name;
    const longName = new Intl.DateTimeFormat("en", { timeZone: value, timeZoneName: "long" })
      .formatToParts(now).find(part => part.type === "timeZoneName")?.value;
    const name = longName && !longName.startsWith("GMT") ? longName : zone.alternativeName;
    const offset = zone.currentTimeFormat.split(" ")[0];
    const label = timezoneLabel(offset, name);
    return { value, label, places: zone.mainCities.filter(Boolean).join(", "),
      aliases: zone.group, keywords: [zone.countryName, zone.currentAbbreviation, ...zone.group] };
  });
  // Keep a saved identifier even when this version of the catalog lacks its group.
  if (current && !options.some(option => option.value === current || option.aliases.includes(current))) {
    const offset = new Intl.DateTimeFormat("en", { timeZone: current, timeZoneName: "longOffset" })
      .formatToParts(now).find(part => part.type === "timeZoneName")?.value ?? "GMT";
    const name = new Intl.DateTimeFormat("en", { timeZone: current, timeZoneName: "long" })
      .formatToParts(now).find(part => part.type === "timeZoneName")?.value;
    options.push({ value: current, label: timezoneLabel(offset.slice(3) || "+00:00", name),
      places: "", aliases: [current], keywords: [current] });
  }
  return options;
}

export function TenantTimezonePicker({ value, disabled, onChange }: {
  value: string; disabled: boolean; onChange: (value: string) => void;
}) {
  const [container, setContainer] = useState<HTMLElement | null>(null);
  const attachTrigger = useCallback((button: HTMLButtonElement | null) => {
    setContainer(button?.closest<HTMLElement>(".vx-admin") ?? null);
  }, []);
  const [open, setOpen] = useState(false);
  const [options] = useState(() => timezoneOptions(value));
  const selected = options.find(option => option.value === value || option.aliases.includes(value));
  return <div className="grid min-w-0 gap-2">
    <label htmlFor="tenant-timezone">Timezone</label>
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger asChild><Button ref={attachTrigger} id="tenant-timezone" type="button" variant="outline" role="combobox"
        aria-expanded={open} disabled={disabled} className="h-auto min-h-10 w-full justify-between text-left font-normal whitespace-normal">
        {selected?.label ?? "Select a timezone"}<ChevronsUpDown aria-hidden="true" />
      </Button></PopoverTrigger>
      <PopoverContent container={container} align="start" aria-label="Choose a timezone" className="w-[var(--radix-popover-trigger-width)] p-0">
        <Command label="Search timezones">
          <CommandInput aria-label="Search timezones" placeholder="Search by timezone, city, or offset…" />
          <CommandList className="max-h-[min(19rem,50dvh)]">
            <CommandEmpty>No matching timezones.</CommandEmpty>
            {options.map(option => <CommandItem key={option.value} value={option.value}
              keywords={[option.label, option.places, ...option.keywords]}
              onSelect={() => { onChange(option === selected ? value : option.value); setOpen(false); }}>
              <span className="min-w-0 flex-1"><span className="block">{option.label}</span>
                {option.places && <small className="block text-xs text-muted-foreground">{option.places}</small>}
              </span>
              {option === selected && <Check aria-label="Selected" />}
            </CommandItem>)}
          </CommandList>
        </Command>
      </PopoverContent>
    </Popover>
  </div>;
}
