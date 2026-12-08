import type { ReactNode } from "react";

import { AdminShell } from "./AdminShell";
import { PageHeader } from "./PageHeader";
import { PageNotice } from "./PageNotice";
import { Pagination } from "./Pagination";
import { TenantList } from "./TenantList";
import { TenantListSkeleton } from "./TenantListSkeleton";
import type { TenantsPageState } from "./tenantTypes";

export function TenantsPage({
  state,
  theme = "dark",
  onSelectTenant,
  onEditTenant,
  onPreviousPage,
  onNextPage,
  headerActions,
}: {
  state: TenantsPageState;
  theme?: "dark" | "light";
  onSelectTenant?: (tenantKey: string) => void;
  onEditTenant?: (tenantKey: string) => void;
  onPreviousPage?: () => void;
  onNextPage?: () => void;
  headerActions?: ReactNode;
}) {
  return (
    <AdminShell headerActions={headerActions} theme={theme}>
      <main
        aria-busy={state.status === "loading" ? "true" : undefined}
        className="mx-auto w-full max-w-[1600px] px-4 py-6 sm:px-6 sm:py-8"
      >
        <PageHeader
          description="Choose a tenant to inspect its flows and calls."
          title="Tenants"
        />
        <section
          aria-label="Tenant directory"
          className="overflow-hidden"
        >
          {state.status === "loading" ? <TenantListSkeleton /> : null}
          {state.status === "unavailable" ? (
            <PageNotice
              kind="unavailable"
              message={state.message}
              title="Tenants unavailable"
            />
          ) : null}
          {state.status === "ready" && state.tenants.length === 0 ? (
            <PageNotice
              kind="empty"
              message="You do not have access to any tenants. Contact an administrator to request access."
              title="No tenants yet"
            />
          ) : null}
          {state.status === "ready" && state.tenants.length > 0 ? (
            <>
              <TenantList
                onSelectTenant={onSelectTenant}
                onEditTenant={onEditTenant}
                tenants={state.tenants}
              />
              {state.pagination ? (
                <Pagination
                  ariaLabel="Tenant pages"
                  onNext={onNextPage}
                  onPrevious={onPreviousPage}
                  pagination={state.pagination}
                />
              ) : null}
            </>
          ) : null}
        </section>
      </main>
    </AdminShell>
  );
}
