import { permissionGroups } from "./access";
import type { Grant, Scope } from "./types";

export function permissionRows(value: Grant[], onChange?: (value: Grant[]) => void) {
  function includeCredentialRead(grants: Grant[]): Grant[] {
    const write = grants.find((grant) => grant.permission === "tenant_api_keys.write");
    if (!write) return grants;
    const read = grants.find((grant) => grant.permission === "tenant_services.read");
    if (!read) return [...grants, { permission: "tenant_services.read", scope: write.scope }];
    if (write.scope === "all_tenants" && read.scope !== "all_tenants") {
      return grants.map((grant) => grant === read ? { ...grant, scope: "all_tenants" } : grant);
    }
    return grants;
  }

  function changeScope(resource: string, scope: Scope, action?: "read" | "write") {
    let next = value.map((grant) =>
      grant.permission === `${resource}.${action ?? "read"}` ||
      (!action && grant.permission === `${resource}.write`)
        ? { ...grant, scope } : grant,
    );
    if (resource === "tenant_services" && action !== "write" && scope === "assigned_tenants") {
      next = next.map((grant) => grant.permission === "tenant_api_keys.write" ? { ...grant, scope } : grant);
    }
    onChange?.(includeCredentialRead(next));
  }

  function toggle(
    resource: string,
    action: "read" | "write",
    checked: boolean,
    scope: Scope,
  ) {
    let next = value.filter(
      (grant) => grant.permission !== `${resource}.${action}`,
    );
    const readResource = resource === "tenant_api_keys" ? "tenant_services" : resource;
    if (checked) {
      next.push({ permission: `${resource}.${action}`, scope });
      if (
        action === "write" &&
        !next.some((grant) => grant.permission === `${readResource}.read`)
      )
        next.push({ permission: `${readResource}.read`, scope });
    } else if (action === "read") {
      next = next.filter((grant) => grant.permission !== `${resource}.write` &&
        !(resource === "tenant_services" && grant.permission === "tenant_api_keys.write"));
    }
    onChange?.(includeCredentialRead(next));
  }
  return permissionGroups.map((group) => {
    const read = value.find(grant => grant.permission === `${group.resource}.read`);
    const write = value.find(grant => grant.permission === `${group.resource}.write`);
    const scope = read?.scope ?? write?.scope ?? (group.tenant ? "assigned_tenants" : "installation");
    const actions = (["read", "write"] as const).flatMap(action => {
      if (action === "read" ? group.writeOnly : group.readOnly) return [];
      const grant = action === "read" ? read : write;
      const actionScope = grant?.scope ?? scope;
      const reserved = action === "write" && group.reservedWrite;
      return [{
        label: action === "read" ? "Read" : "Write",
        checked: !!grant,
        title: reserved ? "Superadmins only" : undefined,
        onToggle: !onChange || reserved ? undefined :
          (checked: boolean) => toggle(group.resource, action, checked, actionScope),
        scope: group.tenant ? actionScope : undefined,
        onScope: !onChange || !grant || !group.tenant ? undefined :
          (next: Scope) => changeScope(group.resource, next, action),
      }];
    });
    return { resource: group.resource, label: group.label, detail: group.detail, actions };
  });
}

export type PermissionRow = ReturnType<typeof permissionRows>[number];
