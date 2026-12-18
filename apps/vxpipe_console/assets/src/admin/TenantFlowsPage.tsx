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
  newFlowHref,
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
  newFlowHref?: string;
  onNewFlow?: () => void;
  onSelectWorkspace?: (destination: TenantDestination) => void;
  onPreviousPage?: () => void;
  onNextPage?: () => void;
  headerActions?: ReactNode;
  workspaceDestinations?: TenantDestination[];
  linkCalls?: boolean;
}) {
  const embedded = useContext(AdminLayoutContext);
  const newFlowAction = onNewFlow ? (
    <Button asChild variant="primary">
      <a
        href={newFlowHref ?? `/admin/tenants/${encodeURIComponent(state.tenant.key)}/flows/new`}
        onClick={(event) => {
          if (shouldInterceptNavigation(event)) {
            event.preventDefault();
            onNewFlow();
          }
        }}
      >
        New flow
      </a>
    </Button>
  ) : null;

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
        {embedded ? (
          <header className="mb-5 flex items-center justify-between gap-4">
            <h1>Flows</h1>
            {newFlowAction}
          </header>
        ) : (
          <>
            <h1 className="sr-only">Flows</h1>
            <TenantWorkspaceNavigation
              active="flows"
              actions={newFlowAction}
              destinations={workspaceDestinations}
              onSelect={onSelectWorkspace}
              tenant={state.tenant}
            />
          </>
        )}
        <section
          aria-label="Flow directory"
          className="overflow-hidden"
        >
          {state.status === "loading" ? <FlowListSkeleton /> : null}
          {state.status === "unavailable" ? (
            <PageNotice
              kind="unavailable"
              message={state.message}
              title="Flows unavailable"
            />
          ) : null}
          {state.status === "ready" && state.flows.length === 0 ? (
            <PageNotice
              kind="empty"
              message="Flows saved for this tenant will appear here."
              title="No flows yet"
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
                  ariaLabel="Flow pages"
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
