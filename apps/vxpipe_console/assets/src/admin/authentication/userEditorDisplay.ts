import { canManageUser, effectiveAccess, hasAssignedGrants } from "./access";
import type { Membership, Role } from "./types";

export function roleChoices(actor: Role, roles: Role[], editable: boolean) {
  return roles
    .filter(role => !editable || canManageUser(actor, role))
    .map(({ id, name }) => ({ id, name }));
}

export type TenantAccessDisplay = ReturnType<typeof tenantAccessDisplay>;

export function tenantAccessDisplay(role: Role) {
  const assigned = hasAssignedGrants(role);
  // Minimal option metadata carries no grants. Read-only viewers still need
  // to see the stored assignments; show the assignment level instead of a
  // grant-derived summary the client cannot compute.
  const unknownGrants = !role.kind && role.grants.length === 0;
  const all =
    !!role.kind || role.grants.some((grant) => grant.scope === "all_tenants");
  const write =
    role.grants.some(
      (grant) =>
        grant.scope === "assigned_tenants" &&
        grant.permission.endsWith(".write"),
    );
  const summary = (access?: Membership["access"]) => {
    const resources = [["calls", "calls"], ["flows", "Flows"], ["tenant_services", "Services"], ["tenant_api_keys", "provider credentials"], ["access_keys", "API keys"]];
    return resources.flatMap(([resource, name]) => {
      const level = effectiveAccess(role, resource, access);
      if (resource === "tenant_api_keys") return level === "write" ? ["Write provider credentials"] : [];
      return level === "none" ? [] : [`${level === "write" ? "Read and write" : "Read"} ${name}`];
    }).join(", ") || "No tenant permissions";
  };
  return {
    assigned,
    unknownGrants,
    all,
    write,
    inherited: summary(),
    summaries: { read: summary("read"), read_write: summary("read_write") },
  };
}
