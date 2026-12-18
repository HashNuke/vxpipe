import type { GuardrailEvaluation } from "@vxpipe/core";
import { attemptsFor, decisionEvents, decisionTotals, failedQuestions, questionsFor, type DecisionsGroup } from "./decisionsMetrics.js";

function projectCheck(check: GuardrailEvaluation) {
  const questions = questionsFor(check);
  const attempts = attemptsFor(check);
  return {
    id: check.id, outcome: check.outcome, event: check.event, durationMs: check.durationMs,
    sourceTurnId: check.sourceTurnId, responseTurnId: check.responseTurnId, candidateAttemptId: check.candidateAttemptId,
    transferInvocationId: check.transferInvocationId, destinationParticipantId: check.destinationParticipantId,
    transferOutcome: check.transferOutcome, errorCode: check.errorCode,
    checkedText: check.contentUnavailable ? undefined : check.checkedText,
    denied: check.contentUnavailable === "denied",
    missingQuestions: !!check.contentUnavailable || (check.questionIds?.length ?? 0) > questions.length || !questions.length,
    missingAttempts: check.attemptIds?.some(id => !attempts.some(attempt => attempt.id === id)),
    model: [check.actualProvider, check.actualModel].filter(Boolean).join(" · "),
    hasTurn: !!(check.sourceTurnId || check.responseTurnId),
    failed: failedQuestions(check), questions, attempts,
  };
}

export type DecisionCheck = ReturnType<typeof projectCheck>;

function projectOwners(checks: GuardrailEvaluation[]) {
  const byOwner = new Map<string, GuardrailEvaluation[]>();
  for (const check of checks) {
    const turn = check.event === "before_turn" ? check.sourceTurnId : check.responseTurnId ?? check.sourceTurnId;
    const owner = turn ? "Turn " + turn : check.transferInvocationId ? "Transfer " + check.transferInvocationId : "Unassigned checks";
    const entries = byOwner.get(owner) ?? [];
    entries.push(check);
    byOwner.set(owner, entries);
  }
  return [...byOwner].map(([owner, entries]) => {
    const totals = decisionTotals(entries);
    return { owner, totals, entries: entries.map(projectCheck) };
  });
}

function timing(values: number[]) {
  if (!values.length) return undefined;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  const median = sorted.length % 2 ? sorted[mid]! : (sorted[mid - 1]! + sorted[mid]!) / 2;
  return { median, p95: sorted[Math.ceil(sorted.length * 0.95) - 1]!, count: sorted.length };
}

export function projectDecisionGroup(group: DecisionsGroup) {
  const events = Object.entries(decisionEvents).flatMap(([key, label]) => {
    const matches = group.checks.filter(check => check.event === key);
    if (!matches.length) return [];
    const outcomes = new Map<string, number>();
    for (const check of matches) outcomes.set(check.outcome, (outcomes.get(check.outcome) ?? 0) + 1);
    return [{ key, label, outcomes: [...outcomes] }];
  });
  return {
    key: group.key, model: group.model, events,
    gate: timing(group.checks.flatMap(c => c.durationMs === undefined ? [] : [c.durationMs])),
    api: timing(group.checks.flatMap(c => attemptsFor(c).flatMap(a => a.durationMs === undefined ? [] : [a.durationMs]))),
    owners: projectOwners(group.checks),
  };
}
