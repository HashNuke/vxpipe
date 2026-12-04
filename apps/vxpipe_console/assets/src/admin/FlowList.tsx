import { FlowRow } from "./FlowRow";
import type { FlowSummary, TenantContext } from "./flowTypes";

export function FlowList({
  flows,
  tenant,
  onSelectFlow,
  onEditFlow,
  linkCalls,
}: {
  flows: FlowSummary[];
  tenant: TenantContext;
  onSelectFlow?: (flowId: string) => void;
  onEditFlow?: (flowId: string) => void;
  linkCalls?: boolean;
}) {
  return (
    <div className="overflow-x-auto">
      <table className="w-full min-w-[760px] table-fixed border-collapse text-left">
        <caption className="sr-only">Call specs</caption>
        <colgroup>
          <col className="w-[34%]" />
          <col className="w-[10%]" />
          <col className="w-[34%]" />
          <col className="w-[22%]" />
        </colgroup>
        <thead className="border-b border-[var(--admin-line)]">
          <tr className="font-mono text-xs font-bold uppercase tracking-[0.05em] text-[var(--admin-muted)]">
            <th className="px-4 py-3" scope="col">Name</th>
            <th className="px-4 py-3 text-right" scope="col">Calls</th>
            <th className="px-4 py-3" scope="col">State</th>
            <th className="px-4 py-3" scope="col">Updated</th>
          </tr>
        </thead>
        <tbody>
          {flows.map((flow) => (
            <FlowRow
              flow={flow}
              key={flow.id}
              linkCalls={linkCalls}
              onSelect={onSelectFlow}
              onEdit={onEditFlow}
              tenant={tenant}
            />
          ))}
        </tbody>
      </table>
    </div>
  );
}
