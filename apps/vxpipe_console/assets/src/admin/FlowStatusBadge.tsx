import type { FlowSummary } from "./flowTypes";
import { publicationChangeClasses, publicationLabel } from "./flowPublication";

export function FlowStatusBadge({ flow }: { flow: FlowSummary }) {
  const version = flow.publishedVersion === undefined ? flow.publishedRevision : flow.publishedVersion;
  const changes = flow.unpublishedChanges ?? (flow.latestRevision !== flow.publishedRevision);
  return <span className={`inline-flex min-h-7 items-center rounded-full border px-2.5 text-xs font-medium whitespace-nowrap ${version !== null && changes ? publicationChangeClasses : "border-[var(--admin-line)] text-[var(--admin-text)]"}`}>
    {publicationLabel(version, changes)}
  </span>;
}
