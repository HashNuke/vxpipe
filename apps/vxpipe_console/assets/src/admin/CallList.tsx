import { CallRow } from "./CallRow";
import type { CallDirectoryItem } from "./callTypes";
import type { TenantContext } from "./flowTypes";

export function CallList({
  calls,
  tenant,
  callHref,
  linkCallDetails,
}: {
  calls: CallDirectoryItem[];
  tenant: TenantContext;
  callHref?: (callId: string) => string;
  linkCallDetails?: boolean;
}) {
  const timezone = tenant.timezone || "UTC";
  return (
    <div aria-label="Calls" className="overflow-x-auto">
      <div className="min-w-[840px]">
        <div
          aria-hidden="true"
          className="grid grid-cols-[minmax(165px,0.75fr)_minmax(250px,1.25fr)_104px_210px_16px] gap-4 border-b border-[var(--admin-line)] px-4 py-3 font-mono text-xs font-bold uppercase tracking-[0.05em] text-[var(--admin-muted)]"
        >
          <span>Caller / destination</span>
          <span>Call Info</span>
          <span>State</span>
          <span>Time ({timezone})</span>
          <span className="sr-only">Open</span>
        </div>
        <ul className="m-0 list-none divide-y divide-[var(--admin-row-line)] p-0">
          {calls.map((call) => (
            <CallRow
              call={call}
              key={call.id}
              linkDetails={linkCallDetails}
              href={callHref?.(call.id)}
              tenant={tenant}
            />
          ))}
        </ul>
      </div>
    </div>
  );
}
