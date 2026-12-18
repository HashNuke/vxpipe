import type { Navigate, Role, User } from "./types";
export function userDirectory({
  users,
  roles,
  actorRole,
  query,
  onQuery,
  onNavigate,
  hrefFor = path => path,
  pagination,
  rolesLimited = false,
}: {
  users: User[];
  roles: Role[];
  actorRole: Role;
  query: URLSearchParams;
  onQuery: (query: URLSearchParams) => void;
  onNavigate: Navigate;
  hrefFor?: (path: string) => string;
  pagination?: { page: number; page_size: number; total: number; total_pages: number };
  /**
   * True when roles came from minimal option metadata (no grants). Tenant
   * summaries then fall back to assignment counts instead of grant analysis.
   */
  rolesLimited?: boolean;
}) {
  const search = query.get("q") ?? "";
  const roleId = query.get("role") ?? "";
  const filtered = pagination
    ? users
    : users.filter(
        (user) =>
          (!roleId || user.roleId === roleId) &&
          user.email.toLowerCase().includes(search.toLowerCase()),
      );
  const pageSize = pagination?.page_size ?? 6;
  const total = pagination?.total ?? filtered.length;
  const page = pagination?.page ?? Math.max(
    1,
    Math.min(
      Number(query.get("page")) || 1,
      Math.max(1, Math.ceil(filtered.length / pageSize)),
    ),
  );
  const shown = pagination ? filtered : filtered.slice((page - 1) * pageSize, page * pageSize);
  function filter(key: string, value: string) {
    const next = new URLSearchParams(query);
    if (value) next.set(key, value);
    else next.delete(key);
    next.delete("page");
    onQuery(next);
  }

  function goToPage(number: number) {
    const next = new URLSearchParams(query);
    next.set("page", String(number));
    onQuery(next);
  }
  return {
    search,
    roleId,
    roles: roles.map(({ id, name }) => ({ id, name })),
    unknownRole: !!roleId && !roles.some(role => role.id === roleId),
    onCreate: actorRole.kind ? () => onNavigate("/users/new") : undefined,
    onSearch: (value: string) => filter("q", value),
    onRole: (value: string) => filter("role", value),
    rows: shown.map(user => {
      const role = roles.find(item => item.id === user.roleId) ?? {
        id: user.roleId, name: "Unknown role", kind: null, grants: [],
      };
      const path = `/users/${user.id}`;
      return {
        id: user.id, email: user.email, enabled: user.enabled,
        role: { name: role.name, kind: role.kind },
        summary: tenantSummary(role, user, rolesLimited),
        href: hrefFor(path),
        onOpen: () => onNavigate(path),
      };
    }),
    pagination: {
      label: `${(page - 1) * pageSize + 1}–${Math.min(page * pageSize, total)} of ${total} users`,
      hasPrevious: page > 1,
      hasNext: page * pageSize < total,
    },
    onPrevious: () => goToPage(page - 1),
    onNext: () => goToPage(page + 1),
  };
}

export type UserDirectory = ReturnType<typeof userDirectory>;

function tenantSummary(role: Role, user: User, rolesLimited: boolean) {
  if (rolesLimited && !role.kind) {
    return user.memberships.length > 0
      ? `${user.memberships.length} assigned`
      : "No tenant access";
  }
  const all =
    role.kind || role.grants.some((grant) => grant.scope === "all_tenants");
  const assigned = role.grants.some(
    (grant) => grant.scope === "assigned_tenants",
  );
  return all
    ? assigned
      ? `All + ${user.memberships.length} assigned`
      : "All tenants"
    : assigned
      ? `${user.memberships.length} assigned`
      : "No tenant access";
}
