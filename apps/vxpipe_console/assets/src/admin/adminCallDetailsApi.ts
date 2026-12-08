import type { CallDetailsSnapshot } from "@vxpipe/core";

import { parseCallInspectionResponse } from "../callInspection";
import type { FlowContext } from "./callTypes";
import type { TenantContext } from "./flowTypes";

export type AdminCallDetails = {
  tenant: TenantContext;
  flow: Pick<FlowContext, "id" | "name">;
  flowRevision: number;
  snapshot: CallDetailsSnapshot;
};

export function parseAdminCallDetails(value: unknown): AdminCallDetails {
  if (
    !record(value) ||
    !exactKeys(value, ["tenant", "flow", "flow_revision", "inspection"]) ||
    !record(value.tenant) ||
    !exactKeys(value.tenant, value.tenant.timezone === undefined ? ["key", "name"] : ["key", "name", "timezone"]) ||
    typeof value.tenant.key !== "string" ||
    value.tenant.key.length === 0 ||
    typeof value.tenant.name !== "string" ||
    value.tenant.name.length === 0 ||
    !record(value.flow) ||
    !exactKeys(value.flow, ["id", "name"]) ||
    typeof value.flow.id !== "string" ||
    value.flow.id.length === 0 ||
    !(value.flow.name === null || typeof value.flow.name === "string") ||
    !Number.isSafeInteger(value.flow_revision) ||
    Number(value.flow_revision) <= 0
  ) {
    throw new Error("Invalid admin call details response");
  }

  return {
    tenant: { key: value.tenant.key, name: value.tenant.name, timezone: typeof value.tenant.timezone === "string" ? value.tenant.timezone : "UTC" },
    flow: { id: value.flow.id, name: value.flow.name },
    flowRevision: Number(value.flow_revision),
    snapshot: parseCallInspectionResponse(value.inspection),
  };
}

function record(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function exactKeys(value: Record<string, unknown>, expected: string[]) {
  const actual = Object.keys(value).sort();
  const sortedExpected = [...expected].sort();
  return (
    actual.length === sortedExpected.length &&
    actual.every((key, index) => key === sortedExpected[index])
  );
}
