import type { PaginationModel } from "./tenantTypes";

export type TenantContext = {
  key: string;
  name: string;
  timezone?: string;
};

export type FlowSummary = {
  id: string;
  name: string | null;
  latestRevision: number;
  publishedRevision: number | null;
  publishedVersion?: number | null;
  unpublishedChanges?: boolean;
  callCount: number;
  updatedAt: string;
};

export type TenantFlowsPageState =
  | { status: "loading"; tenant: TenantContext }
  | { status: "unavailable"; tenant: TenantContext; message: string }
  | {
      status: "ready";
      tenant: TenantContext;
      flows: FlowSummary[];
      pagination: PaginationModel | null;
    };
