import { useState } from "react";

import {
  callFixture,
  callsForFlow,
  type CallFixtureScenario,
} from "./callFixtures";
import { FlowCallsPage } from "./FlowCallsPage";
import { callDetailsStoryHref } from "./adminStoryHref";
import { adminStoryRoute } from "./adminStoryRoute";

// Storybook models the same paginated search contract with this tenant's fixtures.
const searchFlows: import("./flowSearch").FlowSearch = async (query, page) => {
  const options = callFixture("populated").flows.filter((option) =>
    `${option.name ?? ""} ${option.id}`.toLowerCase().includes(query.trim().toLowerCase()),
  );
  return { options: options.slice((page - 1) * 25, page * 25), hasMore: options.length > page * 25 };
};

function shiftTimestamp(value: string, days: number): string;
function shiftTimestamp(value: string | null, days: number): string | null;
function shiftTimestamp(value: string | null, days: number): string | null {
  if (!value) return null;

  const timestamp = new Date(value);
  timestamp.setUTCDate(timestamp.getUTCDate() + days);
  return timestamp.toISOString();
}

export function FlowCallsStory({
  scenario,
  onNavigate,
  theme,
}: {
  onNavigate?: (path: string) => void;
  scenario: CallFixtureScenario;
  theme: "dark" | "light";
}) {
  const [page, setPage] = useState(1);
  const [selectedOverride, setSelectedOverride] = useState<
    string | null | undefined
  >(() => {
    const route = adminStoryRoute(window.location.hash);
    return route.page === "calls" ? route.flowId : undefined;
  });
  const baseState = callFixture(scenario);
  const pagedScenario = scenario === "paginated" || scenario === "populated";
  const pagedState =
    pagedScenario && baseState.status === "ready" && page > 1
      ? {
          ...baseState,
          calls: baseState.calls.map((call, index) => ({
            ...call,
            id: `${call.id.slice(0, -2)}${page}${index}`,
            createdAt: shiftTimestamp(call.createdAt, -28 * (page - 1)),
          })),
          pagination: {
            label:
              scenario === "populated"
                ? page === 2
                  ? "10–18 of 27"
                  : "19–27 of 27"
                : page === 2
                  ? "5–8 of 12"
                  : "9–12 of 12",
            hasPrevious: true,
            hasNext: page < 3,
          },
        }
      : baseState;
  const selectedFlowId =
    selectedOverride === undefined
      ? pagedState.selectedFlowId
      : selectedOverride;
  const allCallsState = callFixture("populated");
  const selectedCalls =
    selectedOverride === undefined
      ? pagedState.status === "ready"
        ? pagedState.calls
        : []
      : selectedFlowId
        ? callsForFlow(selectedFlowId)
        : allCallsState.status === "ready"
          ? allCallsState.calls
          : [];
  const state =
    pagedState.status === "ready"
      ? {
          ...pagedState,
          selectedFlowId,
          calls: selectedCalls,
          pagination:
            selectedOverride === undefined ? pagedState.pagination : null,
        }
      : { ...pagedState, selectedFlowId };

  return (
    <FlowCallsPage
      searchFlows={searchFlows}
      onNextPage={() => setPage((current) => Math.min(3, current + 1))}
      onPreviousPage={() => setPage((current) => Math.max(1, current - 1))}
      onSelectFlow={(flowId) => {
        setSelectedOverride(flowId);
        setPage(1);
        window.history.pushState(
          { flowId },
          "",
          `#/admin/tenants/${encodeURIComponent(state.tenant.key)}/calls${flowId ? `?call_spec_id=${encodeURIComponent(flowId)}` : ""}`,
        );
      }}
      callHref={(callId) =>
        callDetailsStoryHref(state.tenant.key, callId, theme)
      }
      onSelectTenant={() => {
        if (onNavigate) { onNavigate(`/t/${state.tenant.key}/dashboard`); return; }
        window.history.pushState(
          { tenantKey: state.tenant.key },
          "",
          `#/admin/tenants/${encodeURIComponent(state.tenant.key)}/call-specs`,
        );
      }}
      onSelectTenants={() => onNavigate ? onNavigate("/tenants") : window.history.pushState({}, "", "#/admin")}
      onSelectWorkspace={(destination) =>
        onNavigate ? onNavigate(`/t/${state.tenant.key}/${destination}`) : window.history.pushState(
          { destination },
          "",
          `#/admin/tenants/${encodeURIComponent(state.tenant.key)}/${destination}`,
        )
      }
      state={state}
      theme={theme}
    />
  );
}
