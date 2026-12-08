import type { MouseEvent } from "react";

import { FlowStatusBadge } from "./FlowStatusBadge";
import type { FlowSummary, TenantContext } from "./flowTypes";
import { formatAdminDate } from "./formatAdminDate";
import { shouldInterceptNavigation } from "./shouldInterceptNavigation";

export function FlowRow({
  flow,
  tenant,
  onSelect,
  onEdit,
  linkCalls = true,
}: {
  flow: FlowSummary;
  tenant: TenantContext;
  onSelect?: (flowId: string) => void;
  onEdit?: (flowId: string) => void;
  linkCalls?: boolean;
}) {
  const label = flow.name ?? "Untitled flow";
  const href = `/t/${encodeURIComponent(tenant.key)}/calls?flow_id=${encodeURIComponent(flow.id)}`;

  function handleClick(event: MouseEvent<HTMLAnchorElement>) {
    if (!onSelect || !shouldInterceptNavigation(event)) return;
    event.preventDefault();
    onSelect(flow.id);
  }

  return (
    <tr className="border-t border-[var(--admin-row-line)] transition-colors first:border-t-0 hover:bg-[var(--admin-soft)]">
      <th className="truncate px-4 py-4 text-sm font-semibold" scope="row" title={label}>
        <a className="rounded-sm text-[var(--admin-blue)] underline-offset-4 hover:underline" href={`/admin/tenants/${encodeURIComponent(tenant.key)}/flows/${encodeURIComponent(flow.id)}`} onClick={(event) => { if (onEdit && shouldInterceptNavigation(event)) { event.preventDefault(); onEdit(flow.id); } }}>{label}</a>
      </th>
      <td className="px-4 py-4 text-right font-mono text-xs tabular-nums">
        {linkCalls ? (
          <a
            aria-label={`View ${flow.callCount} calls for ${label}`}
            className="rounded-sm text-[var(--admin-blue)] underline-offset-4 hover:underline"
            href={href}
            onClick={handleClick}
          >
            {flow.callCount.toLocaleString()}
          </a>
        ) : (
          flow.callCount.toLocaleString()
        )}
      </td>
      <td className="px-4 py-4">
        <FlowStatusBadge flow={flow} />
      </td>
      <td className="px-4 py-4">
        <time
          className="text-sm text-[var(--admin-muted)]"
          dateTime={flow.updatedAt}
        >
          {formatAdminDate(flow.updatedAt, tenant.timezone)}
        </time>
      </td>
    </tr>
  );
}
