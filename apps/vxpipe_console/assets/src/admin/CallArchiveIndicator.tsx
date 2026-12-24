import { useId, useState, useSyncExternalStore } from "react";
import * as Popover from "@radix-ui/react-popover";
import { FileWarning, ShieldCheck, TriangleAlert } from "lucide-react";
import type { CallDetailsReader } from "@vxpipe/core";

const notices = {
  incomplete: { icon: TriangleAlert, title: "Incomplete recording", text: "Some audio is missing from this recording." },
  history: { icon: FileWarning, title: "Partial history", text: "Some messages or events may be missing from this call’s history." },
  exclusions: { icon: ShieldCheck, title: "Recorded with exclusions", text: "The recording policy excluded some audio from this call." },
};

export function CallArchiveIndicator({ details }: { details: CallDetailsReader }) {
  const snapshot = useSyncExternalStore(details.subscribe, details.getSnapshot, details.getSnapshot);
  const recording = snapshot.call.recording;
  const coverage = recording?.status === "recorded" ? recording.coverage : undefined;
  const [open, setOpen] = useState(false);
  const description = useId();
  const items = [];
  if (coverage === "incomplete") items.push(notices.incomplete);
  if (snapshot.completeness.state === "incomplete") items.push(notices.history);
  if (coverage === "exclusions") items.push(notices.exclusions);
  const first = items[0];
  if (!first) return null;
  const Icon = first.icon;
  const label = items.map(item => item.title).join(", ");
  return <Popover.Root open={open} onOpenChange={setOpen}>
    <Popover.Anchor asChild>
      <button type="button" aria-label={label} aria-describedby={description} aria-expanded={open}
        className="-mx-1 grid size-8 shrink-0 place-items-center rounded-sm hover:bg-[var(--admin-soft)] focus-visible:outline-2"
        onPointerEnter={event => { if (event.pointerType === "mouse") setOpen(true); }}
        onPointerLeave={event => { if (event.pointerType === "mouse" && !event.currentTarget.matches(":focus")) setOpen(false); }}
        onFocus={() => setOpen(true)} onBlur={() => setOpen(false)}
        onClick={() => setOpen(true)} onKeyDown={event => { if (event.key === "Escape") setOpen(false); }}>
        <Icon size={17} color={first === notices.exclusions ? "var(--admin-blue)" : "var(--admin-amber)"} aria-hidden />
        <span className="sr-only" aria-live="polite" id={description}>{items.map(item => item.text).join(" ")}</span>
      </button>
    </Popover.Anchor>
    <Popover.Content side="bottom" sideOffset={4} collisionPadding={12} aria-label={label}
      onOpenAutoFocus={event => event.preventDefault()} onCloseAutoFocus={event => event.preventDefault()}
      className="z-50 w-72 max-w-[calc(100vw-24px)] space-y-3 rounded-md border border-[var(--admin-line)] bg-[var(--admin-panel)] p-3 font-sans text-sm leading-5 text-[var(--admin-ink)] shadow-md">
      {items.map(item => <div key={item.title}>
        <strong className="block">{item.title}</strong>
        <p className="text-[var(--admin-muted)]">{item.text}</p>
      </div>)}
    </Popover.Content>
  </Popover.Root>;
}
