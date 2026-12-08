import type {
  CallDirectoryItem,
  CallDirection,
  CallSummary,
  FlowCallsPageState,
  FlowContext,
} from "./callTypes";
import { flows, demoTenant } from "./flowFixtures";

export const demoFlow: FlowContext = {
  id: flows[0].id,
  name: flows[0].name,
  latestRevision: flows[0].latestRevision,
  publishedRevision: flows[0].publishedRevision,
};

export const calls: CallSummary[] = [
  {
    id: "018f27cb-6f87-7d1c-a61f-8873cb667342",
    flowId: flows[0].id,
    flowName: flows[0].name,
    flowRevision: 3,
    state: "running",
    createdAt: "2026-09-17T02:20:00.000Z",
    startedAt: "2026-09-17T02:20:03.000Z",
    endedAt: null,
    terminalReason: null,
    archiveState: "unconfirmed",
  },
  {
    id: "018f27a2-51d5-77c9-a44f-e5c648bf8495",
    flowId: flows[0].id,
    flowName: flows[0].name,
    flowRevision: 2,
    state: "ended",
    createdAt: "2026-09-16T08:00:00.000Z",
    startedAt: "2026-09-16T08:00:02.000Z",
    endedAt: "2026-09-16T08:01:32.000Z",
    terminalReason: null,
    archiveState: "complete",
  },
  {
    id: "018f2791-f803-781c-9e96-35cc46d612cc",
    flowId: flows[0].id,
    flowName: flows[0].name,
    flowRevision: 4,
    state: "failed",
    createdAt: "2026-09-16T06:10:00.000Z",
    startedAt: null,
    endedAt: "2026-09-16T06:10:01.000Z",
    terminalReason: "session_start_failed",
    archiveState: "incomplete",
  },
  {
    id: "018f271e-4f94-7209-a69c-3df2d1523a3f",
    flowId: flows[0].id,
    flowName: flows[0].name,
    flowRevision: 3,
    state: "admitting",
    createdAt: "2026-09-15T12:00:00.000Z",
    startedAt: null,
    endedAt: null,
    terminalReason: null,
    archiveState: "unconfirmed",
  },
  {
    id: "018f2708-76d2-72f5-885c-d2d62a8a8ea1",
    flowId: flows[0].id,
    flowName: flows[0].name,
    flowRevision: 1,
    state: "prepared",
    createdAt: "2026-09-15T09:30:00.000Z",
    startedAt: null,
    endedAt: null,
    terminalReason: null,
    archiveState: "unconfirmed",
  },
];

const flowCalls: Record<string, CallSummary[]> = {
  [flows[0].id]: calls,
  [flows[1].id]: [
    {
      ...calls[1],
      id: "018f26f2-3bd6-73cd-b778-03150883006a",
      flowId: flows[1].id,
      flowName: flows[1].name,
      flowRevision: 2,
    },
    {
      ...calls[4],
      id: "018f26d9-1f04-7e4e-81c9-362cbab1d5f8",
      flowId: flows[1].id,
      flowName: flows[1].name,
      flowRevision: 1,
    },
  ],
  [flows[2].id]: [
    {
      ...calls[4],
      id: "018f26a1-76e8-74f0-bc09-f65a2f7e3002",
      flowId: flows[2].id,
      flowName: flows[2].name,
      flowRevision: 1,
    },
  ],
  [flows[3].id]: [
    {
      ...calls[1],
      id: "018f2677-b50a-75d7-9267-bd72827f4aa2",
      flowId: flows[3].id,
      flowName: flows[3].name,
      flowRevision: 7,
    },
  ],
};

function flowContext(flowId: string): FlowContext | null {
  const flow = flows.find(
    (candidate) => candidate.id === flowId,
  );

  return flow
    ? {
        id: flow.id,
        name: flow.name,
        latestRevision: flow.latestRevision,
        publishedRevision: flow.publishedRevision,
      }
    : null;
}

function directoryItem(call: CallSummary): CallDirectoryItem {
  const phone = callPhone[call.id] ?? { direction: "unknown", phoneNumber: null };
  return {
    id: call.id,
    flowId: call.flowId,
    flowName: call.flowName,
    flowRevision: call.flowRevision,
    state:
      call.state === "ended" || call.state === "failed" ? "ended" : "ongoing",
    direction: phone.direction,
    phoneNumber: phone.phoneNumber,
    createdAt: call.createdAt,
    durationMs: call.startedAt && call.endedAt ? Math.max(0, Date.parse(call.endedAt) - Date.parse(call.startedAt)) : null,
  };
}

// Remote numbers are projected from the persisted call: the inbound caller
// for incoming calls, the dialed destination for outgoing calls, and a
// truthful fallback for browser rows or historical rows without numbers.
const callPhone: Record<string, { direction: CallDirection; phoneNumber: string | null }> = {
  "018f27cb-6f87-7d1c-a61f-8873cb667342": { direction: "incoming", phoneNumber: "+15550001001" },
  "018f27a2-51d5-77c9-a44f-e5c648bf8495": { direction: "incoming", phoneNumber: null },
  "018f2791-f803-781c-9e96-35cc46d612cc": { direction: "web", phoneNumber: null },
  "018f271e-4f94-7209-a69c-3df2d1523a3f": { direction: "incoming", phoneNumber: null },
  "018f2708-76d2-72f5-885c-d2d62a8a8ea1": { direction: "unknown", phoneNumber: null },
  "018f26f2-3bd6-73cd-b778-03150883006a": { direction: "outgoing", phoneNumber: "+15550001004" },
  "018f26d9-1f04-7e4e-81c9-362cbab1d5f8": { direction: "unknown", phoneNumber: null },
  "018f26a1-76e8-74f0-bc09-f65a2f7e3002": { direction: "unknown", phoneNumber: null },
  "018f2677-b50a-75d7-9267-bd72827f4aa2": { direction: "outgoing", phoneNumber: "+15550001005" },
};

export function callsForFlow(flowId: string): CallDirectoryItem[] {
  return (flowCalls[flowId] ?? []).map(directoryItem);
}

export function callsForTenant(): CallDirectoryItem[] {
  return Object.values(flowCalls)
    .flat()
    .map(directoryItem)
    .sort(
      (left, right) => Date.parse(right.createdAt) - Date.parse(left.createdAt),
    );
}

export function callContext(callId: string): {
  flow: FlowContext;
  calls: CallSummary[];
} | null {
  for (const [flowId, flowCallList] of Object.entries(
    flowCalls,
  )) {
    if (flowCallList.some((call) => call.id === callId)) {
      const flow = flowContext(flowId);
      return flow ? { flow, calls: flowCallList } : null;
    }
  }

  return null;
}

export type CallFixtureScenario =
  | "populated"
  | "loading"
  | "empty"
  | "filtered"
  | "no-filter-matches"
  | "unknown-filter"
  | "unavailable"
  | "truncated-options"
  | "long-content"
  | "paginated";

export function callFixture(
  scenario: CallFixtureScenario,
): FlowCallsPageState {
  const context = {
    tenant: { ...demoTenant, timezone: "America/New_York" },
    flows: flows.map(({ id, name }) => ({ id, name })),
    selectedFlowId: null,
  };
  switch (scenario) {
    case "loading":
      return { status: "loading", ...context };
    case "empty":
      return { status: "ready", ...context, calls: [], pagination: null };
    case "filtered":
      return {
        status: "ready",
        ...context,
        selectedFlowId: flows[1].id,
        calls: callsForFlow(flows[1].id),
        pagination: null,
      };
    case "no-filter-matches":
      return {
        status: "ready",
        ...context,
        selectedFlowId: flows[1].id,
        calls: [],
        pagination: null,
      };
    case "unknown-filter":
      return {
        status: "ready",
        ...context,
        selectedFlowId: "removed-flow",
        calls: [],
        pagination: null,
      };
    case "unavailable":
      return {
        status: "unavailable",
        ...context,
        message:
          "Calls could not be loaded. Try again after storage is available.",
      };
    case "truncated-options":
      return {
        status: "ready",
        ...context,
        flowsTruncated: true,
        calls: callsForTenant(),
        pagination: null,
      };
    case "long-content":
      return {
        status: "ready",
        tenant: {
          key: "tn_international_customer_experience_operations_southeast_asia_2026",
          name: "International customer experience and delivery operations",
          timezone: "America/New_York",
        },
        flows: [
          {
            id: "international-priority-delivery-rescheduling-and-exception-resolution",
            name: "International priority delivery rescheduling and exception resolution",
          },
        ],
        selectedFlowId: null,
        calls: callsForTenant().slice(0, 4),
        pagination: null,
      };
    case "paginated":
      return {
        status: "ready",
        ...context,
        calls: callsForTenant()
          .slice(0, 4)
          .map((call) => ({
            ...call,
            flowId:
              "international-priority-delivery-rescheduling-and-exception-resolution",
            flowName:
              "International priority delivery rescheduling and exception resolution",
          })),
        pagination: {
          label: "1–4 of 12",
          hasPrevious: false,
          hasNext: true,
        },
      };
    case "populated":
      return {
        status: "ready",
        ...context,
        calls: callsForTenant(),
        pagination: {
          label: "1–9 of 27",
          hasPrevious: false,
          hasNext: true,
        },
      };
  }
}
