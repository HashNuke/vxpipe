import type { ReactNode } from "react";
import { CallIdentity } from "./CallIdentity";
import { Breadcrumbs, type BreadcrumbItem } from "./Breadcrumbs";

export function CallDetailsConsoleHeader({
  breadcrumbs,
  callId,
  flowRevision,
  indicator,
}: {
  breadcrumbs: BreadcrumbItem[];
  callId: string;
  flowRevision: number | null;
  indicator?: ReactNode;
}) {
  return (
    <div className="flex min-h-9 min-w-0 items-center gap-3 sm:gap-6">
      <span className="hidden shrink-0 sm:inline font-sans text-base font-bold tracking-[-0.03em] text-[var(--admin-ink)]">Vxpipe</span>
      <div className="flex min-w-0 items-center gap-2 has-[[role=alert]]:flex-wrap has-[[role=alert]]:gap-y-0">
        <Breadcrumbs compact items={breadcrumbs} />
        <CallIdentity indicator={indicator} callId={callId} flowRevision={flowRevision} />
      </div>
    </div>
  );
}
