import type { TenantContext } from "./flowTypes";

import {
  flowFixture,
  type FlowFixtureScenario,
} from "./flowFixtures";
import { TenantFlowsPage } from "./TenantFlowsPage";

export function TenantFlowsStory({
  tenant,
  canCreate = true,
  page = 1,
  onPage,
  scenario,
  onNavigate,
  theme,
}: {
  tenant?: TenantContext;
  canCreate?: boolean;
  page?: number;
  onPage?: (page: number) => void;
  onNavigate?: (path: string) => void;
  scenario: FlowFixtureScenario;
  theme: "dark" | "light";
}) {
  const newFlowHref = `?id=vxpipe-console-flow-editor-page--new-flow&viewMode=story&args=theme:${theme}`;
  const fixture = flowFixture(scenario);
  const baseState = tenant ? { ...fixture, tenant } : fixture;
  const state =
    scenario === "paginated" && baseState.status === "ready" && page > 1
      ? {
          ...baseState,
          flows: baseState.flows.map((flow, index) => ({
            ...flow,
            id: `${flow.id}-p${page}`,
            name: `${flow.name ?? flow.id} · page ${page}`,
            updatedAt: `2026-08-${String(24 - page * 4 - index).padStart(2, "0")}T09:00:00.000Z`,
          })),
          pagination: {
            label: page === 2 ? "5–8 of 12" : "9–12 of 12",
            hasPrevious: true,
            hasNext: page < 3,
          },
        }
      : baseState;

  return (
    <TenantFlowsPage
      newFlowHref={newFlowHref}
      onNewFlow={canCreate && onNavigate ? () => window.open(newFlowHref, "_blank", "noopener") : undefined}
      onEditFlow={onNavigate ? () => onNavigate(`/t/${state.tenant.key}/editor`) : undefined}
      onNextPage={() => onPage?.(Math.min(3, page + 1))}
      onPreviousPage={() => onPage?.(Math.max(1, page - 1))}
      onSelectFlow={(flowId) => {
        if (onNavigate) { onNavigate(`/t/${state.tenant.key}/calls?flow_id=${encodeURIComponent(flowId)}`); return; }
        window.history.pushState(
          { flowId },
          "",
          `#/admin/tenants/${encodeURIComponent(state.tenant.key)}/calls?flow_id=${encodeURIComponent(flowId)}`,
        );
      }}
      onSelectTenants={() => {
        if (onNavigate) { onNavigate("/tenants"); return; }
        window.history.pushState({}, "", "#/admin");
      }}
      onSelectWorkspace={(destination) => {
        if (onNavigate) { onNavigate(`/t/${state.tenant.key}/${destination}`); return; }
        window.history.pushState(
          { destination },
          "",
          `#/admin/tenants/${encodeURIComponent(state.tenant.key)}/${destination}`,
        );
      }}
      state={state}
      theme={theme}
    />
  );
}
