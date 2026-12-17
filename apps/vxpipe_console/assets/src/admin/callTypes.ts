import type { PaginationModel } from "./tenantTypes";
import type { TenantContext } from "./flowTypes";

export type CallDirection = "incoming" | "outgoing" | "web" | "unknown";

export type FlowContext = {
  id: string;
  name: string | null;
  latestRevision: number;
  publishedRevision: number | null;
};

export type CallLifecycleState =
  | "prepared"
  | "admitting"
  | "running"
  | "ended"
  | "failed";

export type CallArchiveState = "complete" | "incomplete" | "unconfirmed";

export type CallDirectoryState = "ongoing" | "ended";

export type CallDirectoryItem = {
  id: string;
  flowId: string;
  flowName: string | null;
  flowRevision: number;
  state: CallDirectoryState;
  direction: CallDirection;
  phoneNumber: string | null;
  localAccountName?: string;
  localExtension?: string | null;
  durationMs?: number | null;
  createdAt: string;
};

export type CallSummary = {
  id: string;
  flowId: string;
  flowName: string | null;
  flowRevision: number;
  state: CallLifecycleState;
  createdAt: string;
  startedAt: string | null;
  endedAt: string | null;
  terminalReason: string | null;
  archiveState: CallArchiveState;
};

type TenantCallsContext = {
  tenant: TenantContext;
  flows: Array<Pick<FlowContext, "id" | "name">>;
  flowsTruncated?: boolean;
  selectedFlowId: string | null;
};

export type FlowCallsPageState = TenantCallsContext &
  (
    | { status: "loading" }
    | { status: "unavailable"; message: string }
    | {
        status: "ready";
        calls: CallDirectoryItem[];
        pagination: PaginationModel | null;
      }
  );
