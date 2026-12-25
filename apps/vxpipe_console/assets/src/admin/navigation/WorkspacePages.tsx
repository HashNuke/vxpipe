import { useEffect, useState } from "react";
import { Link, Navigate, useLocation, useNavigate, useParams } from "react-router";
import { TenantDirectoryView } from "./TenantDirectoryView";
import { DashboardView } from "./DashboardView";
import { useConsoleNavigation } from "./navigationContext";
import type { DashboardData } from "./navigationApi";
import { useTenantDirectory } from "./useTenantDirectory";
import { Pagination } from "../Pagination";
import { canCreateTenants, hasTenantServiceRead } from "../authentication/access";

export function WorkspaceDirectory() {
  const { data, session } = useConsoleNavigation();
  const location = useLocation();
  const navigate = useNavigate();
  const justSaved = location.state?.tenantSaved === true;
  useEffect(() => {
    if (justSaved) void navigate(location.pathname + location.search, { replace: true, state: null });
  }, [justSaved, location.pathname, location.search, navigate]);
  const search = useTenantDirectory();
  const canCreate = !!session && canCreateTenants(session.role);
  if (location.pathname === "/tenants" && data.directoryAccess && data.scope === "all" &&
      canCreate && hasTenantServiceRead(session.role) && search.state === "ready" &&
      !search.query && search.page === 1 && search.result?.pagination.total === 0) {
    return <Navigate to="/getting-started" replace />;
  }
  const tenants = search.result?.tenants ?? [];
  return <TenantDirectoryView title="Tenants" justSaved={justSaved}
    state={!data.directoryAccess ? "no-access" : search.state} tenants={tenants}
    query={search.query} onQueryChange={search.setQuery} canCreate={canCreate}
    link={(href, children, label) => <Link to={href} aria-label={label}>{children}</Link>}
    pagination={search.result && search.result.pagination.totalPages > 1 ? <Pagination ariaLabel="Tenant pages" pagination={{ label: `Page ${search.page} of ${search.result.pagination.totalPages}`, hasPrevious: search.page > 1, hasNext: search.page < search.result.pagination.totalPages }} onPrevious={() => search.setPage(search.page - 1)} onNext={() => search.setPage(search.page + 1)} /> : null}
  />;
}
export function WorkspaceDashboard() {
  const { data } = useConsoleNavigation();
  return <WorkspaceDashboardView openingOnboarding={!!data.tenant?.onboardingPending}>
    <TenantDashboard />
  </WorkspaceDashboardView>;
}

export function WorkspaceDashboardView({ openingOnboarding, children }: {
  openingOnboarding: boolean;
  children: React.ReactNode;
}) {
  return openingOnboarding ? <p role="status">Opening onboarding…</p> : children;
}

function TenantDashboard() {
  const { tenantKey = "" } = useParams();
  const { api, data, fail } = useConsoleNavigation();
  const [result, setResult] = useState<DashboardData>();
  const [unavailable, setUnavailable] = useState(false);
  useEffect(() => {
    const controller = new AbortController();
    setResult(undefined); setUnavailable(false);
    api.dashboard(tenantKey, controller.signal).then(value => {
      if (!controller.signal.aborted) setResult(value);
    }).catch(error => { if (!controller.signal.aborted) { setUnavailable(true); fail(error); } });
    return () => controller.abort();
  }, [api, data, tenantKey, fail]);
  const current = result?.tenant.key === tenantKey ? result : undefined;
  const tenant = current?.tenant ?? data.tenant;
  return (
    <DashboardView
      tenant={tenant ? { name: tenant.name, dashboardPath: tenant.dashboardPath, timezone: tenant.timezone } : undefined}
      state={unavailable ? "unavailable" : current ? "ready" : "loading"}
      recentCalls={data.tenant?.capabilities.calls.read ? current?.recentCalls : undefined}
      callsPath={`/t/${tenantKey}/calls`}
      callHref={id => `/admin/tenants/${tenantKey}/calls/${encodeURIComponent(id)}`}
      link={(href, label) => <Link to={href}>{label}</Link>}
    />
  );
}
