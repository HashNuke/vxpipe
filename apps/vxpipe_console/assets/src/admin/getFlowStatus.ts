import type { FlowSummary } from "./flowTypes";

export function getFlowStatus(
  flow: Pick<FlowSummary, "latestRevision" | "publishedRevision">,
) {
  return flow.publishedRevision === null ? "draft" as const : "published" as const;
}
