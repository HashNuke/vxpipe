import { formatAdminDate } from "./formatAdminDate";
import { shouldInterceptNavigation } from "./shouldInterceptNavigation";
import type { TenantSummary } from "./tenantTypes";

export function TenantRow({
  tenant,
  onSelect,
  onEdit,
}: {
  tenant: TenantSummary;
  onSelect?: (tenantKey: string) => void;
  onEdit?: (tenantKey: string) => void;
}) {
  const href = `/admin/tenants/${encodeURIComponent(tenant.key)}`;
  const editHref = `/tenants/${encodeURIComponent(tenant.key)}/edit`;

  function handleClick(event: React.MouseEvent<HTMLAnchorElement>) {
    if (!onSelect || !shouldInterceptNavigation(event)) return;
    event.preventDefault();
    onSelect(tenant.key);
  }

  function handleEditClick(event: React.MouseEvent<HTMLAnchorElement>) {
    if (!onEdit || !shouldInterceptNavigation(event)) return;
    event.preventDefault();
    onEdit(tenant.key);
  }

  return (
    <li className="grid min-w-0 grid-cols-[minmax(0,1.4fr)_minmax(0,1fr)_auto] items-center gap-4 px-3 py-4 sm:grid-cols-[minmax(0,1.4fr)_minmax(0,1fr)_minmax(120px,0.55fr)_auto] sm:px-4">
      <span className="min-w-0">
        <span className="block truncate text-sm font-semibold">{tenant.name}</span>
        <span className="mt-1 block text-xs text-[var(--admin-muted)] sm:hidden">
          {formatAdminDate(tenant.createdAt, tenant.timezone)}
        </span>
      </span>
      <span
        className="truncate font-mono text-xs text-[var(--admin-muted)]"
        title={tenant.key}
      >
        {tenant.key}
      </span>
      <time
        className="hidden text-sm text-[var(--admin-muted)] sm:block"
        dateTime={tenant.createdAt}
      >
        {formatAdminDate(tenant.createdAt, tenant.timezone)}
      </time>
      <span className="navigation-tenant-actions">
        <a aria-label={`View ${tenant.name}`} href={href} onClick={handleClick}>View</a>
        {tenant.canEdit && <a aria-label={`Edit ${tenant.name}`} href={editHref} onClick={handleEditClick}>Edit</a>}
      </span>
    </li>
  );
}
