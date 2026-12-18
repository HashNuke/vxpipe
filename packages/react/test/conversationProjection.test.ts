import { expect, test } from "vitest";
import { projectConversation } from "../src/conversationProjection.js";
import { defaultConversationFilters } from "../src/conversationFilters.js";
import { allHistoryFilters } from "../src/historyFilters.js";

test("the conversation projection omits denied evidence and hidden tool payloads before pagination", () => {
  const occurredAt = "2026-09-16T08:00:00Z";
  const result = projectConversation({
    messages: [], activities: [], events: [], participants: [], state: "ended", metricsEnabled: false, alignment: "unavailable",
    toolCalls: [{ id: "tool", occurredAt, name: "Lookup", status: "completed", request: "hidden payload", response: "hidden result" }],
    guardrails: [{ id: "check", occurredAt, participantId: "agent", event: "before_turn", outcome: "blocked",
      contentUnavailable: "denied", checkedText: "hidden input", attempts: [],
      questions: [{ id: "q", question: "hidden question", ordinal: 0, requiredAnswer: "yes",
        outcome: "failed", thresholdHundredths: 70 }] }],
  }, defaultConversationFilters, { ...allHistoryFilters, tools: "Only calls" });
  expect(result.items.map(item => item.kind)).toContain("tools");
  expect(result.items.flatMap(item => item.checks.map(check => check.id))).toEqual(["check"]);
  expect(JSON.stringify(result)).not.toContain("hidden");
});
