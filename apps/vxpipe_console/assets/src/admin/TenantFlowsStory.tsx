import { useState } from "react";

import {
  flowFixture,
  type FlowFixtureScenario,
} from "./flowFixtures";
import { TenantFlowsPage } from "./TenantFlowsPage";

export function TenantFlowsStory({
  scenario,
  onNavigate,
  theme,
}: {
  onNavigate?: (path: string) => void;
  scenario: FlowFixtureScenario;
  theme: "dark" | "light";
}) {
  const [page, setPage] = useState(1);
  const baseState = flowFixture(scenario);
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
      onNewFlow={onNavigate ? () => onNavigate(`/t/${state.tenant.key}/editor`) : undefined}
      onEditFlow={onNavigate ? () => onNavigate(`/t/${state.tenant.key}/editor`) : undefined}
      onNextPage={() => setPage((current) => Math.min(3, current + 1))}
      onPreviousPage={() => setPage((current) => Math.max(1, current - 1))}
      onSelectFlow={(flowId) => {
        if (onNavigate) { onNavigate(`/t/${state.tenant.key}/calls?call_spec_id=${encodeURIComponent(flowId)}`); return; }
        window.history.pushState(
          { flowId },
          "",
          `#/admin/tenants/${encodeURIComponent(state.tenant.key)}/calls?call_spec_id=${encodeURIComponent(flowId)}`,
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
