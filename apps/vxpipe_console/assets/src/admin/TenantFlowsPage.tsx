import { AdminLayoutContext } from "./AdminLayoutContext";
import { useContext, type ReactNode } from "react";

import { shouldInterceptNavigation } from "./shouldInterceptNavigation";
import { AdminShell } from "./AdminShell";
import { Button } from "./Button";
import { FlowList } from "./FlowList";
import { FlowListSkeleton } from "./FlowListSkeleton";
import type { TenantFlowsPageState } from "./flowTypes";
import { PageNotice } from "./PageNotice";
import { Pagination } from "./Pagination";
import { TenantWorkspaceNavigation, type TenantDestination } from "./TenantWorkspaceNavigation";

export function TenantFlowsPage({
  state,
  theme = "dark",
  onSelectTenants,
  onSelectFlow,
  onEditFlow,
  onNewFlow,
  onSelectWorkspace,
  onPreviousPage,
  onNextPage,
  headerActions,
  workspaceDestinations,
  linkCalls,
}: {
  state: TenantFlowsPageState;
  theme?: "dark" | "light";
  onSelectTenants?: () => void;
  onSelectFlow?: (flowId: string) => void;
  onEditFlow?: (flowId: string) => void;
  onNewFlow?: () => void;
  onSelectWorkspace?: (destination: TenantDestination) => void;
  onPreviousPage?: () => void;
  onNextPage?: () => void;
  headerActions?: ReactNode;
  workspaceDestinations?: TenantDestination[];
  linkCalls?: boolean;
}) {
  const embedded = useContext(AdminLayoutContext);
  return (
    <AdminShell
      breadcrumbs={[
        { label: "Tenants", href: "/admin", onSelect: onSelectTenants },
        { label: state.tenant.name },
      ]}
      headerActions={headerActions}
      theme={theme}
    >
      <main
        aria-busy={state.status === "loading" ? "true" : undefined}
        className="mx-auto w-full max-w-[1600px] px-4 pb-6 sm:px-6"
      >
        <h1 className={embedded ? "mb-5" : "sr-only"}>Call Specs</h1>
        <TenantWorkspaceNavigation
          active="call-specs"
          destinations={workspaceDestinations}
          onSelect={onSelectWorkspace}
          tenant={state.tenant}
        />
        {onNewFlow ? (
          <div className="flex justify-end py-4">
            <Button asChild variant="primary">
              <a
                href={`/admin/tenants/${encodeURIComponent(state.tenant.key)}/call-specs/new`}
                onClick={(event) => {
                  if (shouldInterceptNavigation(event)) {
                    event.preventDefault();
                    onNewFlow();
                  }
                }}
              >
                New call spec
              </a>
            </Button>
          </div>
        ) : null}
        <section
          aria-label="Call spec directory"
          className="overflow-hidden"
        >
          {state.status === "loading" ? <FlowListSkeleton /> : null}
          {state.status === "unavailable" ? (
            <PageNotice
              kind="unavailable"
              message={state.message}
              title="Call specs unavailable"
            />
          ) : null}
          {state.status === "ready" && state.flows.length === 0 ? (
            <PageNotice
              kind="empty"
              message="Call specs saved for this tenant will appear here."
              title="No call specs yet"
            />
          ) : null}
          {state.status === "ready" && state.flows.length > 0 ? (
            <>
              <FlowList
                flows={state.flows}
                linkCalls={linkCalls}
                onSelectFlow={onSelectFlow}
                onEditFlow={onEditFlow}
                tenant={state.tenant}
              />
              {state.pagination ? (
                <Pagination
                  ariaLabel="Call spec pages"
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
