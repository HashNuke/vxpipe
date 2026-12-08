import type { FlowSearch } from "./flowSearch";
import { useContext, type ReactNode } from "react";
import { AdminLayoutContext } from "./AdminLayoutContext";

import { AdminShell } from "./AdminShell";
import { CallList } from "./CallList";
import { CallListSkeleton } from "./CallListSkeleton";
import { FlowCombobox } from "./FlowCombobox";
import type { FlowCallsPageState } from "./callTypes";
import { PageNotice } from "./PageNotice";
import { Pagination } from "./Pagination";
import {
  TenantWorkspaceNavigation,
  type TenantDestination,
} from "./TenantWorkspaceNavigation";

export function FlowCallsPage({
  state,
  searchFlows,
  theme = "dark",
  onSelectTenants,
  onSelectTenant,
  onSelectWorkspace,
  onSelectFlow,
  callHref,
  onPreviousPage,
  onNextPage,
  headerActions,
  workspaceDestinations,
  linkCallDetails,
}: {
  state: FlowCallsPageState;
  searchFlows?: FlowSearch;
  theme?: "dark" | "light";
  onSelectTenants?: () => void;
  onSelectTenant?: () => void;
  onSelectWorkspace?: (destination: TenantDestination) => void;
  onSelectFlow?: (flowId: string | null) => void;
  callHref?: (callId: string) => string;
  onPreviousPage?: () => void;
  onNextPage?: () => void;
  headerActions?: ReactNode;
  workspaceDestinations?: TenantDestination[];
  linkCallDetails?: boolean;
}) {
  const embedded = useContext(AdminLayoutContext);
  const selectedFlow = state.selectedFlowId
    ? state.flows.find(({ id }) => id === state.selectedFlowId)
    : null;
  const unknownFilter = Boolean(
    state.selectedFlowId && !selectedFlow,
  );

  return (
    <AdminShell
      breadcrumbs={[
        { label: "Tenants", href: "/admin", onSelect: onSelectTenants },
        {
          label: state.tenant.name,
          href: `/admin/tenants/${encodeURIComponent(state.tenant.key)}`,
          onSelect: onSelectTenant,
        },
      ]}
      headerActions={headerActions}
      theme={theme}
    >
      <main
        aria-busy={state.status === "loading" ? "true" : undefined}
        className="mx-auto w-full max-w-[1600px] px-4 pb-6 sm:px-6"
      >
        <TenantWorkspaceNavigation
          active="calls"
          destinations={workspaceDestinations}
          onSelect={onSelectWorkspace}
          tenant={state.tenant}
        />
        <header className="mb-4 flex items-center justify-between gap-4">
          <h1 className={embedded ? undefined : "sr-only"}>Calls</h1>
          <div className="ml-auto w-64 min-w-0">
            <FlowCombobox
              key={state.tenant.key}
              search={searchFlows}
              onSelect={onSelectFlow}
              options={state.flows}
              selectedId={state.selectedFlowId}
              unknownSelection={unknownFilter}
            />
          </div>
        </header>
        {state.flowsTruncated && !searchFlows ? (
          <p className="mb-4 text-xs text-[var(--admin-muted)]">
            Showing the first 100 flows. Open Flows to find another.
          </p>
        ) : null}
        <section aria-label="Call directory" className="overflow-hidden">
          {state.status === "loading" ? <CallListSkeleton /> : null}
          {state.status === "unavailable" ? (
            <PageNotice
              kind="unavailable"
              message={state.message}
              title="Calls unavailable"
            />
          ) : null}
          {state.status === "ready" && unknownFilter ? (
            <PageNotice
              kind="unavailable"
              message="This flow is not available for this tenant. Choose All flows or select another flow."
              title="Unknown flow"
            />
          ) : null}
          {state.status === "ready" &&
          !unknownFilter &&
          state.calls.length === 0 ? (
            <PageNotice
              kind="empty"
              message={
                selectedFlow
                  ? "Calls using this flow will appear here."
                  : "Calls for this tenant will appear here."
              }
              title={selectedFlow ? "No matching calls" : "No calls yet"}
            />
          ) : null}
          {state.status === "ready" &&
          !unknownFilter &&
          state.calls.length > 0 ? (
            <>
              <CallList
                calls={state.calls}
                linkCallDetails={linkCallDetails}
                callHref={callHref}
                tenant={state.tenant}
              />
              {state.pagination ? (
                <Pagination
                  ariaLabel="Call pages"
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
