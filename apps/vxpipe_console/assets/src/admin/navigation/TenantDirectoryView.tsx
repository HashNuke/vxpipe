import { useState, useCallback, type ReactNode } from "react";
import { Button } from "../Button";
import { PageToast } from "../PageToast";
import { Search } from "lucide-react";
import { formatAdminRelativeTime } from "../formatAdminRelativeTime";

import { formatTenantCallTooltip } from "../formatAdminTimestamp";

export type DirectoryTenant = { key: string; name: string; timezone?: string; createdAt?: string; canSetup?: boolean; canEdit?: boolean };
export type DirectoryLink = (href: string, children: ReactNode, label?: string) => ReactNode;
export function DirectorySkeleton({ label = "Loading tenants" }: { label?: string }) {
  return <div role="status" aria-label={label} className="animate-pulse motion-reduce:animate-none"><span className="sr-only">{label}</span>{[0, 1, 2, 3].map(row => <div key={row} className="flex min-h-20 flex-col justify-center gap-3 border-b border-[var(--admin-line)] px-3"><span className="h-4 w-40 max-w-full rounded bg-[var(--admin-soft)]" /><span className="h-3 w-64 max-w-full rounded bg-[var(--admin-soft)]" /></div>)}</div>;
}
export function TenantDirectoryView({ title, state, tenants, query, onQueryChange, canCreate, link, pagination, justSaved = false, as: Container = "main" }: {
  justSaved?: boolean; as?: "main" | "section"; title: string; state: "ready" | "loading" | "unavailable" | "no-access"; tenants: DirectoryTenant[];
  query: string; onQueryChange: (query: string) => void; canCreate: boolean; link: DirectoryLink; pagination?: ReactNode;
}) {
  const [notice, setNotice] = useState(justSaved);
  const dismiss = useCallback(() => setNotice(false), []);
  return <Container aria-busy={state === "loading" || undefined}>
    <div className="navigation-heading tenant-directory-heading">
      <h1>{title}</h1>
      <div className="tenant-directory-controls">
        {state !== "no-access" && <label className="navigation-filter"><Search size={16} aria-hidden /><input aria-label="Find a tenant" title="Search by name or tenant key" placeholder="Search tenants" value={query} onChange={event => onQueryChange(event.target.value)} maxLength={120} /></label>}
        {canCreate && <Button asChild variant="primary" className="shrink-0">{link("/tenants/new", "New tenant")}</Button>}
      </div>
    </div>
    {state === "loading" ? <DirectorySkeleton /> : state === "unavailable" ? <div role="alert"><DirectoryEmpty title="Tenants unavailable">We could not load your tenants.</DirectoryEmpty></div> : state === "no-access" ? <DirectoryEmpty title="No tenant access">You do not have access to any tenants. Contact an administrator to request access.</DirectoryEmpty> : !tenants.length ? <DirectoryEmpty title={query ? "No matching tenants" : "No tenants yet"}>{query ? "Try another name or tenant key." : canCreate ? "Create a tenant to get started." : "You do not have access to any tenants. Contact an administrator to request access."}</DirectoryEmpty> : <ul className="navigation-directory">{tenants.map(tenant => {
      const canEdit = tenant.canEdit === true;
      return <li key={tenant.key}>
        <span className="navigation-tenant-identity"><strong>{link(`/t/${tenant.key}/dashboard`, tenant.name)}</strong>{tenant.createdAt && <span className="navigation-tenant-meta"><time dateTime={tenant.createdAt} title={formatTenantCallTooltip(tenant.createdAt, tenant.timezone ?? "UTC")}>Created {formatAdminRelativeTime(tenant.createdAt)}</time></span>}</span>
        <span className="navigation-tenant-actions">
          {link(`/t/${tenant.key}/dashboard`, "View", `View ${tenant.name}`)}
          {canEdit && link(`/tenants/${encodeURIComponent(tenant.key)}/edit`, "Edit", `Edit ${tenant.name}`)}
        </span>
      </li>;
    })}</ul>}
    {state === "ready" ? pagination : null}
    {notice && <PageToast message="Tenant changes saved." onDismiss={dismiss} />}
  </Container>;
}
export function DirectoryEmpty({ title, children }: { title: string; children: string }) {
  return <div className="navigation-empty"><h2>{title}</h2><p>{children}</p></div>;
}
