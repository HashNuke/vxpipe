import { ArrowUpRight, Globe, PhoneIncoming, PhoneOff, PhoneOutgoing } from "lucide-react";

import { CopyButton } from "./CopyButton";
import { CallStateBadge } from "./CallStateBadge";
import type { CallDirectoryItem, CallDirection } from "./callTypes";
import type { TenantContext } from "./flowTypes";
import { formatCallDuration } from "./formatCallDuration";
import {
  formatTenantCallTimestamp,
  formatTenantCallTooltip,
} from "./formatAdminTimestamp";

const directionIcon: Record<CallDirection, typeof PhoneIncoming> = {
  incoming: PhoneIncoming,
  outgoing: PhoneOutgoing,
  web: Globe,
  unknown: PhoneOff,
};

const directionLabel: Record<CallDirection, string> = {
  incoming: "Incoming call",
  outgoing: "Outgoing call",
  web: "Web call",
  unknown: "Unknown call",
};

const directionColor: Record<CallDirection, string> = {
  incoming: "text-[var(--admin-green)]",
  outgoing: "text-[var(--admin-blue)]",
  web: "text-[var(--admin-muted)]",
  unknown: "text-[var(--admin-muted)]",
};

function phoneLabel(call: CallDirectoryItem): string {
  if (call.phoneNumber) return call.phoneNumber;
  if (call.direction === "web") return "Web call";
  return call.localAccountName ? "Withheld" : "Unknown number";
}

export function CallRow({
  call,
  tenant,
  href,
  linkDetails = true,
}: {
  call: CallDirectoryItem;
  tenant: TenantContext;
  href?: string;
  linkDetails?: boolean;
}) {
  const DirectionIcon = directionIcon[call.direction] ?? PhoneOff;
  const label = phoneLabel(call);
  const timezone = tenant.timezone || "UTC";
  const direction = directionLabel[call.direction] ?? "Call";
  const tooltip = formatTenantCallTooltip(call.createdAt, timezone);

  const local = call.localAccountName && (call.direction === "incoming" || call.direction === "outgoing")
    ? (call.direction === "incoming" ? "To " : "From ") + call.localAccountName + (call.localExtension ? " · " + call.localExtension : "")
    : null;
  const content = (
    <>
      <span className="flex min-w-0 self-start items-center gap-2 font-mono text-sm font-semibold" title={direction}>
        <DirectionIcon aria-label={direction} role="img" className={`size-4 shrink-0 ${directionColor[call.direction]}`} />
        <span className="min-w-0">
          <span className="block truncate">{label}</span>
          {local &&
            <span className="mt-1 block truncate font-sans text-xs font-normal text-[var(--admin-muted)]" title={call.localAccountName}>
              {local}
            </span>}
        </span>
      </span>
      <span className="col-start-3 flex self-start">
        <CallStateBadge state={call.state} />
      </span>
      <span className="min-w-0 tabular-nums">
        <time className="block whitespace-nowrap text-sm" dateTime={call.createdAt} title={tooltip}>
          {formatTenantCallTimestamp(call.createdAt, timezone)}
        </time>
        <span className="mt-1 block text-xs text-[var(--admin-muted)]">
          {formatCallDuration(call.state === "ended" ? call.durationMs : null)}
        </span>
      </span>
      {linkDetails ? (
        <ArrowUpRight
          aria-hidden="true"
          className="size-4 text-[var(--admin-muted)] transition-colors group-hover:text-[var(--admin-ink)]"
        />
      ) : (
        <span aria-hidden="true" />
      )}
    </>
  );

  const rowClass = "col-span-full row-start-1 grid grid-cols-subgrid self-stretch items-center py-3 text-inherit no-underline";
  return (
    <li className={`group grid min-w-0 grid-cols-[minmax(165px,0.75fr)_minmax(250px,1.25fr)_104px_210px_16px] items-center gap-x-4 px-4 ${linkDetails ? "hover:bg-[var(--admin-soft)]" : ""}`}>
      {linkDetails ? (
        <a
          aria-label={`Open call ${call.id}, ${direction}${label === direction ? "" : `, ${label}`}${local ? ", " + local : ""} (opens in a new tab)`}
          className={rowClass}
          href={href ?? `/admin/tenants/${encodeURIComponent(tenant.key)}/calls/${encodeURIComponent(call.id)}`}
          rel="noopener noreferrer"
          target="_blank"
          title="Open call in a new tab"
        >
          {content}
        </a>
      ) : <div className={rowClass}>{content}</div>}
      <div role="group" aria-label="Call info" className="pointer-events-none col-start-2 row-start-1 min-w-0 self-start pt-3 pb-2">
        <div className="flex min-w-0 items-baseline gap-2 text-sm">
          <span className="truncate" title={call.flowName ?? call.flowId}>{call.flowName ?? call.flowId}</span>
          <span className="shrink-0 text-xs text-[var(--admin-muted)]">v{call.flowRevision}</span>
        </div>
        <div className="flex min-w-0 items-center gap-1">
          <code className="pointer-events-auto truncate text-xs text-[var(--admin-muted)]" title={call.id}>{call.id}</code>
          <span className="pointer-events-auto shrink-0">
            <CopyButton iconOnly value={call.id} aria-label={`Copy call ID ${call.id}`} />
          </span>
        </div>
      </div>
    </li>
  );
}
