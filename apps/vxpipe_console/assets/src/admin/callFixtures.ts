import type {
  CallDirectoryItem,
  CallSummary,
  FlowCallsPageState,
  FlowContext,
} from "./callTypes";
import { flows, demoTenant, longFlow, pagedFlow } from "./flowFixtures";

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

export function directoryItem(call: CallSummary): CallDirectoryItem {
  const phone = callPhone[call.id] ?? { direction: "unknown", phoneNumber: null };
  return {
    id: call.id,
    flowId: call.flowId,
    flowName: call.flowName,
    flowRevision: call.flowRevision,
    state:
      call.state === "ended" || call.state === "failed" ? "ended" : "ongoing",
    ...phone,
    createdAt: call.createdAt,
    durationMs: call.startedAt && call.endedAt ? Math.max(0, Date.parse(call.endedAt) - Date.parse(call.startedAt)) : null,
  };
}

// Remote numbers are projected from the persisted call: the inbound caller
// for incoming calls, the dialed destination for outgoing calls, and a
// truthful fallback for browser rows or historical rows without numbers.
const callPhone: Record<string, Pick<CallDirectoryItem, "direction" | "phoneNumber" | "localAccountName" | "localExtension">> = {
  "018f27cb-6f87-7d1c-a61f-8873cb667342": { direction: "incoming", phoneNumber: "+15550001001", localAccountName: "Library desk", localExtension: "101" },
  "018f27a2-51d5-77c9-a44f-e5c648bf8495": { direction: "outgoing", phoneNumber: "+15550001002", localAccountName: "Library desk", localExtension: "101" },
  "018f2791-f803-781c-9e96-35cc46d612cc": { direction: "web", phoneNumber: null },
  "018f271e-4f94-7209-a69c-3df2d1523a3f": { direction: "incoming", phoneNumber: null },
  "018f2708-76d2-72f5-885c-d2d62a8a8ea1": { direction: "unknown", phoneNumber: null },
  "018f26f2-3bd6-73cd-b778-03150883006a": { direction: "outgoing", phoneNumber: "+15550001004" },
  "018f26d9-1f04-7e4e-81c9-362cbab1d5f8": { direction: "unknown", phoneNumber: null },
  "018f26a1-76e8-74f0-bc09-f65a2f7e3002": { direction: "unknown", phoneNumber: null },
  "018f2677-b50a-75d7-9267-bd72827f4aa2": { direction: "outgoing", phoneNumber: "+15550001005" },
};

function shiftTimestamp(value: string, days: number): string;
function shiftTimestamp(value: string | null, days: number): string | null;
function shiftTimestamp(value: string | null, days: number): string | null {
  if (!value) return null;

  const timestamp = new Date(value);
  timestamp.setUTCDate(timestamp.getUTCDate() + days);
  return timestamp.toISOString();
}

// Build list rows and detail links from the same deterministic call records.
// Keep the original nine calls separate so dashboard and page-one totals stay fixed.
const originals = Object.values(flowCalls).flat()
  .sort((left, right) => Date.parse(right.createdAt) - Date.parse(left.createdAt));
const otherFlows = [2, 3].flatMap(page => flows.map((flow, index) => ({
  ...pagedFlow(flow, page, index), sourceId: flow.id,
})));
export const searchableFlows = [...flows, ...otherFlows, longFlow];

function copyCall(source: CallSummary, suffix: string, days: number, flow?: FlowContext): CallSummary {
  const id = flow
    ? suffix + source.id.slice(suffix.length)
    : source.id.slice(0, -suffix.length) + suffix;
  callPhone[id] = callPhone[source.id];
  return {
    ...source, id,
    flowId: flow ? flow.id : source.flowId,
    flowName: flow ? flow.name : source.flowName,
    createdAt: shiftTimestamp(source.createdAt, days),
    startedAt: shiftTimestamp(source.startedAt, days),
    endedAt: shiftTimestamp(source.endedAt, days),
  };
}

const pages = [originals, ...[2, 3].map(page => originals.map((call, index) =>
  copyCall(call, `${page}${index}`, -28 * (page - 1)),
))];
const longPages = [1, 2, 3].map(page => originals.slice(0, 4).map((call, index) =>
  copyCall(call, `a${page}${index}`, -28 * (page - 1), longFlow),
));
const otherCalls = otherFlows.flatMap((flow, index) => flowCalls[flow.sourceId].map((call, row) =>
  copyCall(call, `b${index}${row}`, 0, flow),
));
const detailCalls = [...pages.flat(), ...longPages.flat(), ...otherCalls];

export function directoryPage(page: number, longNames: boolean): CallDirectoryItem[] {
  return (longNames ? longPages : pages)[page - 1].map(directoryItem);
}

export function callsForFlow(flowId: string, page = 1): CallDirectoryItem[] {
  return [...pages[page - 1], ...otherCalls, ...longPages[page - 1]]
    .filter(call => call.flowId === flowId)
    .map(directoryItem);
}

export function callsForTenant(): CallDirectoryItem[] {
  return originals.map(directoryItem);
}

export function callContext(callId: string): {
  flow: FlowContext;
  page: number;
  call: CallSummary;
} | null {
  const selected = detailCalls.find(call => call.id === callId);
  const flow = searchableFlows.find(item => item.id === selected?.flowId);
  if (!flow || !selected) return null;
  const source = flow.id === longFlow.id ? longPages : pages;
  const page = source.findIndex(rows => rows.includes(selected)) + 1 || 1;
  return { flow, page, call: selected };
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
        flows: [longFlow],
        selectedFlowId: null,
        calls: callsForTenant().slice(0, 4),
        pagination: null,
      };
    case "paginated":
      return {
        status: "ready",
        ...context,
        calls: directoryPage(1, true),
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
