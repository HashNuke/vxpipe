import { useEffect, useState } from "react";

import {
  callFixture,
  callsForFlow,
  type CallFixtureScenario,
} from "./callFixtures";
import { flows, pagedFlow } from "./flowFixtures";
import type { TenantContext } from "./flowTypes";
import { FlowCallsPage } from "./FlowCallsPage";
import { callDetailsStoryHref } from "./adminStoryHref";
import { adminStoryRoute } from "./adminStoryRoute";

// Other directory pages are alternate presentations of the same fixture calls.
const pagedOptions = [2, 3].flatMap(page => flows.map((flow, index) => ({
  ...pagedFlow(flow, page, index), sourceId: flow.id,
})));
const searchable = [...flows, ...pagedOptions];
const searchFlows: import("./flowSearch").FlowSearch = async (query, page) => {
  const options = searchable.filter(option =>
    `${option.name ?? ""} ${option.id}`.toLowerCase().includes(query.trim().toLowerCase()),
  );
  return { options: options.slice((page - 1) * 25, page * 25), hasMore: options.length > page * 25 };
};

function callsPage() {
  const page = new URLSearchParams(location.hash.split("?")[1]).get("page");
  return page === "2" || page === "3" ? Number(page) : 1;
}

function hashFilter() {
  const route = adminStoryRoute(window.location.hash.replace(/\?page=[123]$/, ""));
  return route.page === "calls" ? route.flowId ?? null : undefined;
}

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
  tenant,
  filter,
  onFilter,
  onNavigate,
  theme,
}: {
  tenant?: TenantContext;
  filter?: string | null;
  onFilter?: (flowId: string | null) => void;
  onNavigate?: (path: string) => void;
  scenario: CallFixtureScenario;
  theme: "dark" | "light";
}) {
  const [page, setPage] = useState(callsPage);
  const [localFilter, setLocalFilter] = useState<string | null | undefined>(hashFilter);
  useEffect(() => {
    const restore = () => {
      if (!onFilter) setLocalFilter(hashFilter());
      setPage(callsPage());
    };
    window.addEventListener("popstate", restore);
    return () => window.removeEventListener("popstate", restore);
  }, [onFilter]);
  const selectedOverride = onFilter ? filter ?? undefined : localFilter;
  const clearFilter = selectedOverride === null && ["filtered", "unknown-filter", "no-filter-matches"].includes(scenario);
  const fixture = callFixture(clearFilter ? "populated" : scenario);
  const baseState = tenant ? { ...fixture, tenant } : fixture;
  const pagedScenario = scenario === "paginated" || scenario === "populated" || clearFilter;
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
              scenario !== "paginated"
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
  const extra = pagedOptions.find(option => option.id === selectedFlowId);
  const options = selectedFlowId && !pagedState.flows.some(flow => flow.id === selectedFlowId)
    ? [...pagedState.flows, ...searchable.filter(flow => flow.id === selectedFlowId)]
    : pagedState.flows;
  const state = pagedState.status === "ready" && selectedOverride != null
    ? {
        ...pagedState,
        flows: options,
        selectedFlowId,
        calls: scenario === "empty" ? [] : extra
          ? callsForFlow(extra.sourceId).map(call => ({ ...call, flowId: extra.id, flowName: extra.name }))
          : callsForFlow(selectedOverride),
        pagination: null,
      }
    : { ...pagedState, selectedFlowId };

  function showPage(next: number) {
    const key = encodeURIComponent(state.tenant.key);
    const workspacePath = `/t/${key}/calls`;
    const href = onFilter ? workspacePath : `/admin/tenants/${key}/calls`;
    window.history.pushState(onFilter ? {} : { workspaceReturn: workspacePath }, "", `#${href}?page=${next}`);
    setPage(next);
  }

  return (
    <FlowCallsPage
      searchFlows={scenario === "truncated-options" ? undefined : searchFlows}
      onNextPage={() => showPage(Math.min(3, page + 1))}
      onPreviousPage={() => showPage(Math.max(1, page - 1))}
      onSelectFlow={(flowId) => {
        setPage(1);
        if (onFilter) { onFilter(flowId); return; }
        setLocalFilter(flowId);
        window.history.pushState(
          { flowId, workspaceReturn: `/t/${state.tenant.key}/calls` },
          "",
          `#/admin/tenants/${encodeURIComponent(state.tenant.key)}/calls${flowId ? `?flow_id=${encodeURIComponent(flowId)}` : ""}`,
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
          `#/admin/tenants/${encodeURIComponent(state.tenant.key)}/flows`,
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
