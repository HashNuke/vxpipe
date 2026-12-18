import type { ActivityEvent, GuardrailEvaluation, Message, ProtocolEvent, ToolCall } from "@vxpipe/core";
import { isTechnicalEvent, type ConversationFilters } from "./conversationFilters.js";
import { guardrailTimeline, type GuardrailRow } from "./guardrailTimeline.js";
import type { HistoryFilters } from "./historyFilters.js";
import type { ConsoleSnapshot } from "./types.js";

type ConversationInput = Pick<ConsoleSnapshot, "timelineOrder" | "guardrails" | "messages" | "activities" |
  "toolCalls" | "events" | "participants" | "metricsEnabled" | "alignment" | "state">;

type TimelineItem =
  | { kind: "messages"; id: string; occurredAt: string; value: Message }
  | { kind: "events"; id: string; occurredAt: string; value: ActivityEvent }
  | { kind: "tools"; id: string; occurredAt: string; value: ToolCall }
  | { kind: "guardrails"; id: string; occurredAt: string; value: GuardrailRow }
  | { kind: "logs"; id: string; occurredAt: string; value: ProtocolEvent };

function timeline(
  snapshot: ConversationInput,
  filters: ConversationFilters,
  privateRows: GuardrailRow[],
  withheldTools: Set<string>,
): TimelineItem[] {
  const items: TimelineItem[] = [];
  if (filters.messages)
    items.push(
      ...snapshot.messages
        .filter((message) => message.text.trim() !== "")
        .map((value) => ({
          kind: "messages" as const,
          id: value.id,
          occurredAt: value.occurredAt,
          value,
        })),
    );
  if (filters.events || filters.technical)
    items.push(
      ...snapshot.activities
        .filter((value) => isTechnicalEvent(value.eventKind) ? filters.technical : filters.events)
        .map((value) => ({
        kind: "events" as const,
        id: value.id,
        occurredAt: value.occurredAt,
        value,
      })),
    );
  if (filters.tools)
    items.push(
      ...snapshot.toolCalls.filter(tool => !withheldTools.has(tool.id)).map((value) => ({
        kind: "tools" as const,
        id: value.id,
        occurredAt: value.occurredAt,
        value,
      })),
    );
  if (filters.logs)
    items.push(
      ...snapshot.events
        .filter((event) => event.protocol === "rtvi")
        .slice(-500)
        .map((value) => ({
          kind: "logs" as const,
          id: value.id,
          occurredAt: value.occurredAt,
          value,
        })),
    );
  for (const row of privateRows) items.push({kind: "guardrails", id: row.id, occurredAt: row.occurredAt, value: row});
  const order = new Map(snapshot.timelineOrder?.map((key, index) => [key, index]));
  const entityKinds = {guardrails: "guardrail", messages: "message", events: "activity", tools: "tool-call", logs: "protocol-event" };
  const position = (item: TimelineItem) => order.get(`${entityKinds[item.kind]}:${item.id}`) ?? 0;
  return items.sort(
    (left, right) =>
      left.occurredAt.localeCompare(right.occurredAt) ||
      position(left) - position(right),
  );
}

function visibleCheck(check: GuardrailEvaluation): GuardrailEvaluation {
  const { id, participantId, occurredAt, event, outcome, contentUnavailable, deliveredFactId, transferOutcome } = check;
  return { id, participantId, occurredAt, event, outcome, contentUnavailable, deliveredFactId, transferOutcome,
    questions: contentUnavailable ? [] : check.questions, attempts: [] };
}

export function projectConversation(snapshot: ConversationInput, filters: ConversationFilters, historyFilters?: HistoryFilters) {
  const projected = historyFilters && guardrailTimeline(snapshot.guardrails ?? [], snapshot.messages, snapshot.toolCalls, historyFilters);
  const allowDetails = !historyFilters || historyFilters.tools === "With details";
  const items = timeline(snapshot, filters, projected?.privateRows ?? [], projected?.withheldTools ?? new Set()).map(item => {
    if (item.kind === "guardrails") {
      const { checks, ...value } = item.value;
      return { ...item, value, checks: checks.map(visibleCheck) };
    }
    if (item.kind === "tools") {
      const { id, occurredAt, name, status, request } = item.value;
      return { ...item, value: allowDetails ? item.value : { id, occurredAt, name, status },
        initialDetail: request !== undefined ? "request" as const : "response" as const,
        checks: projected?.toolChecks.get(item.id)?.map(visibleCheck) ?? [] };
    }
    return { ...item, checks: item.kind === "messages" ? projected?.messageChecks.get(item.id)?.map(visibleCheck) ?? [] : [] };
  });
  const { participants, metricsEnabled, alignment, state } = snapshot;
  return {
    items, history: !!historyFilters, allChecks: historyFilters?.guardrails === "All",
    showAgent: new Set(snapshot.guardrails?.map(c => c.participantId)).size > 1,
    snapshot: { participants, metricsEnabled, alignment, state,
      toolCalls: snapshot.toolCalls.map(({ id, toolCallId }) => ({ id, toolCallId })) },
  };
}

export type ConversationProjection = ReturnType<typeof projectConversation>;
