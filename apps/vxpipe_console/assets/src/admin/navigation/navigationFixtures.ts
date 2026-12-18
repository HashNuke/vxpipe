import { canCreateTenants, operationalGrants } from "../authentication/access";
import { roles, users } from "../authentication/fixtures";
import type { Role, User } from "../authentication/types";
export type Persona = "all" | "single" | "multiple" | "member" | "mixed" | "none" | "platform-reader" | "service-reader";
const tenantActions = new Set(operationalGrants("assigned_tenants").map(grant => grant.permission));

export function directoryIdentity(user: User, role: Role) {
  const directoryAccess = canCreateTenants(role) || role.grants.some(({ permission }) =>
    permission === "tenants.read" || tenantActions.has(permission));
  return { user, role, directoryAccess };
}

export function navigationFixture(persona: Persona): { role: Role; user: User; directoryAccess: boolean } {
  const user = persona === "single" ? users[3] : persona === "multiple" ? users[2] : persona === "none" ? users[7] : persona === "all" ? users[0] : users[4];
  const custom: Partial<Record<Persona, Role>> = {
    none: { ...roles[3], grants: [] },
    mixed: { ...roles[3], name: "Global call reader", grants: [{ permission: "calls.read", scope: "all_tenants" }, { permission: "tenant_services.read", scope: "assigned_tenants" }] },
    "platform-reader": { ...roles[3], name: "Platform service reader", grants: [{ permission: "platform_services.read", scope: "installation" }] },
    "service-reader": { ...roles[3], name: "Tenant service reader", grants: [{ permission: "tenant_services.read", scope: "assigned_tenants" }] },
  };
  return directoryIdentity(user, custom[persona] ?? roles.find(item => item.id === user.roleId)!);
}
