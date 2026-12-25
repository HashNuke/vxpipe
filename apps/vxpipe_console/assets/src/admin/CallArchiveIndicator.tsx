import { useId, useLayoutEffect, useRef, useState, useSyncExternalStore } from "react";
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
  const description = useId();
  const [hadWarning, setHadWarning] = useState(false);
  const items = [];
  if (coverage === "incomplete") items.push(notices.incomplete);
  if (snapshot.completeness.state === "incomplete") items.push(notices.history);
  if (coverage === "exclusions") items.push(notices.exclusions);
  if (items.length && !hadWarning) setHadWarning(true);
  return <>
    <span id={description} aria-live="polite" aria-atomic="true" className="sr-only">
      {items.length ? items.map(item => item.text).join(" ") : hadWarning ? "Call warnings cleared" : ""}
    </span>
    {items.length > 0 && <NoticeButton items={items} description={description} />}
  </>;
}

function NoticeButton({ items, description }: { items: (typeof notices)[keyof typeof notices][]; description: string }) {
  const [open, setOpen] = useState(false);
  const trigger = useRef<HTMLButtonElement>(null);
  const [offset, setOffset] = useState(4);
  useLayoutEffect(() => {
    const button = trigger.current;
    const toolbar = button?.closest(".vx-console")?.querySelector(".vx-call-header");
    if (!open || !button || !toolbar) return;
    const position = () => setOffset(4 + Math.max(0,
      toolbar.getBoundingClientRect().bottom - button.getBoundingClientRect().bottom));
    position();
    const observer = new ResizeObserver(position);
    observer.observe(toolbar);
    observer.observe(button);
    return () => observer.disconnect();
  }, [open]);
  const first = items[0];
  const Icon = first.icon;
  const label = items.map(item => item.title).join(", ");
  return <Popover.Root open={open} onOpenChange={setOpen}>
    <Popover.Anchor asChild>
      <button ref={trigger} type="button" aria-label={label} aria-describedby={description} aria-expanded={open}
        className="-mx-1 grid size-8 shrink-0 place-items-center rounded-sm hover:bg-[var(--admin-soft)] focus-visible:outline-2"
        onPointerEnter={event => { if (event.pointerType === "mouse") setOpen(true); }}
        onPointerLeave={event => { if (event.pointerType === "mouse" && !event.currentTarget.matches(":focus")) setOpen(false); }}
        onFocus={() => setOpen(true)} onBlur={() => setOpen(false)}
        onClick={() => setOpen(true)} onKeyDown={event => { if (event.key === "Escape") setOpen(false); }}>
        <Icon size={17} color={first === notices.exclusions ? "var(--admin-blue)" : "var(--admin-amber)"} aria-hidden />
      </button>
    </Popover.Anchor>
    <Popover.Content side="bottom" sideOffset={offset} collisionPadding={12} aria-label={label}
      onOpenAutoFocus={event => event.preventDefault()} onCloseAutoFocus={event => event.preventDefault()}
      className="z-50 max-h-[var(--radix-popover-content-available-height)] overflow-y-auto w-72 max-w-[calc(100vw-24px)] space-y-3 rounded-md border border-[var(--admin-line)] bg-[var(--admin-panel)] p-3 font-sans text-sm leading-5 text-[var(--admin-ink)] shadow-md">
      {items.map(item => <div key={item.title}>
        <strong className="block">{item.title}</strong>
        <p className="text-[var(--admin-muted)]">{item.text}</p>
      </div>)}
    </Popover.Content>
  </Popover.Root>;
}
