import type { Navigate, Role } from "./types";

export function roleDirectory({
  roles, affectedUsers, onNavigate, hrefFor = path => path, pagination, onPage,
}: {
  roles: Role[];
  // A missing count means the role detail request failed. Never infer zero.
  affectedUsers: Record<string, number>;
  onNavigate: Navigate;
  hrefFor?: (path: string) => string;
  pagination?: { page: number; total: number; total_pages: number };
  onPage: (page: number) => void;
}) {
  return {
    onCreate: () => onNavigate("/roles/new"),
    rows: roles.map(({ id, name, kind }) => {
      const path = `/roles/${id}`;
      return { id, name, kind, count: affectedUsers[id], href: hrefFor(path), open: () => onNavigate(path) };
    }),
    pagination: pagination && {
      hasPrevious: pagination.page > 1,
      hasNext: pagination.page < pagination.total_pages,
      label: `${pagination.total} roles · Page ${pagination.page} of ${Math.max(1, pagination.total_pages)}`,
      onPrevious: () => onPage(pagination.page - 1),
      onNext: () => onPage(pagination.page + 1),
    },
  };
}

export type RoleDirectory = ReturnType<typeof roleDirectory>;
