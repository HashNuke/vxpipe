import { createContext, useContext, useState } from "react";
import {
  autoUpdate,
  flip,
  FloatingPortal,
  offset,
  shift,
  useDismiss,
  useFloating,
  useFocus,
  useHover,
  useInteractions,
  useRole,
} from "@floating-ui/react";

export function timelineFormatters(timeZone?: string) {
  const clock = new Intl.DateTimeFormat(undefined, { timeZone, hour: "numeric", minute: "2-digit" });
  const full = new Intl.DateTimeFormat(undefined, {
    timeZone, weekday: "long", year: "numeric", month: "long", day: "numeric",
    hour: "numeric", minute: "2-digit", second: "2-digit", timeZoneName: "long",
  });
  return { clock, full, zone: timeZone ?? clock.resolvedOptions().timeZone };
}

export const TimelineFormatters = createContext(timelineFormatters());

export type RecordingTarget = { label: string; seek: () => void };

export function TimelineTimestamp({
  target,
  occurredAt,
  theme,
}: {
  target?: RecordingTarget;
  occurredAt: string;
  theme: "light" | "dark";
}) {
  const [open, setOpen] = useState(false);
  const instant = new Date(occurredAt);
  const { clock, full, zone } = useContext(TimelineFormatters);
  const visible = clock.format(instant);
  const { refs, floatingStyles, context } = useFloating({
    open,
    onOpenChange: setOpen,
    placement: "bottom-end",
    whileElementsMounted: autoUpdate,
    middleware: [offset(8), flip(), shift({ padding: 8 })],
  });
  const hover = useHover(context, { move: false });
  const focus = useFocus(context);
  const dismiss = useDismiss(context);
  const role = useRole(context, { role: "tooltip" });
  const { getReferenceProps, getFloatingProps } = useInteractions([
    hover,
    focus,
    dismiss,
    role,
  ]);

  return (
    <>
      {target ? (
        <button
          type="button"
          className="vx-timestamp vx-recording-jump"
          ref={refs.setReference}
          aria-label={`Seek recording to ${target.label}`}
          {...getReferenceProps({ onClick: target.seek })}
        >
          <time dateTime={occurredAt}>{target.label}</time>
        </button>
      ) : (
        <time
          ref={refs.setReference}
          className="vx-timestamp"
          dateTime={occurredAt}
          tabIndex={0}
          aria-label={`${visible}; show local and UTC time`}
          {...getReferenceProps()}
        >
          {visible}
        </time>
      )}
      {open && (
        <FloatingPortal>
          <div
            ref={refs.setFloating}
            className="vx-timestamp-tooltip"
            data-vx-theme={theme}
            style={floatingStyles}
            {...getFloatingProps()}
          >
            <div>
              <span>Local · {zone}</span>
              <strong>{full.format(instant)}</strong>
            </div>
            <div>
              <span>UTC</span>
              <strong>{instant.toISOString()}</strong>
            </div>
          </div>
        </FloatingPortal>
      )}
    </>
  );
}
