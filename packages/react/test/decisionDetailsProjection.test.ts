import type { GuardrailEvaluation } from "@vxpipe/core";
import { expect, test } from "vitest";
import { projectDecisionGroup } from "../src/decisionDetailsProjection.js";

test("denied evidence stays out of the detail view while counts and timing remain available", () => {
  const hidden: GuardrailEvaluation = {
    id: "one", participantId: "agent", occurredAt: "2026-09-16T08:00:00Z", event: "before_turn",
    outcome: "blocked", sourceTurnId: "turn", contentUnavailable: "denied", checkedText: "hidden input",
    questions: [{ id: "q", question: "hidden question", ordinal: 0, requiredAnswer: "yes",
      outcome: "failed", thresholdHundredths: 70 }], durationMs: 100, attempts: [],
  };
  const group = projectDecisionGroup({ key: "a", participantId: "agent", model: "Policy", metrics: new Map(),
    checks: [hidden, { ...hidden, id: "two", durationMs: 200 }] });
  expect(JSON.stringify(group)).not.toContain("hidden");
  expect(group.gate).toEqual({ median: 150, p95: 200, count: 2 });
  expect(group.owners[0]?.totals.evaluations).toBe(2);
  expect(group.owners[0]?.entries[0]?.denied).toBe(true);
});
