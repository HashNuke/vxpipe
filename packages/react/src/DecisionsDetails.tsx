import type { GuardrailAttempt, GuardrailEvaluation } from "@vxpipe/core";
import { useEffect, useRef } from "react";
import { decisionEvents, decisionTotals, type DecisionsGroup } from "./decisionsMetrics.js";

import { projectDecisionGroup, type DecisionCheck } from "./decisionDetailsProjection.js";

type DetailGroup = ReturnType<typeof projectDecisionGroup>;
const format = (value: number) => value.toLocaleString();
const count = (n: number, singular: string, plural = singular + "s") => `${format(n)} ${n === 1 ? singular : plural}`;
const readable = (value: string) => value[0]!.toUpperCase() + value.slice(1).replaceAll("_", " ");
const duration = (ms: number | undefined) => ms === undefined ? "unavailable" : format(ms) + " ms";

function Attempt({ attempt }: { attempt: GuardrailAttempt }) {
  const { inputTokens, outputTokens, totalTokens } = attempt;
  const tokens = (amount: number | undefined) => amount === undefined ? "unavailable" : format(amount);
  return <li><strong>Attempt {attempt.ordinal + 1}</strong>{attempt.retryOf || attempt.ordinal > 0 ? " · Retry" : ""}
    {" · "}{readable(attempt.outcome)}{attempt.errorCode && ` · ${readable(attempt.errorCode)}`}
    {" · API duration "}{duration(attempt.durationMs)}
    <p>{inputTokens === undefined && outputTokens === undefined && totalTokens === undefined ? "Token usage unavailable" :
      `Input ${tokens(inputTokens)} · Output ${tokens(outputTokens)} · Total ${tokens(totalTokens)} tokens`}</p>
    <p>Reported model {attempt.model ?? "unavailable"}{attempt.provider && ` · ${attempt.provider}`}</p>
    {attempt.costs?.length ? attempt.costs.map(cost => <p key={cost.currency}>Cost {cost.currency} {cost.amount}</p>) : <p>Cost unavailable</p>}
    {attempt.requestId && <p>Request {attempt.requestId}</p>}
  </li>;
}

function Check({ check, onShowGuardrail }: { check: DecisionCheck; onShowGuardrail?: (id: string) => void }) {
  const { questions, attempts, failed, hasTurn, model } = check;
  return <details className="vx-decisions-check" data-outcome={check.outcome}>
    <summary><strong>{decisionEvents[check.event]}</strong> · {readable(check.outcome)}
      {check.outcome === "blocked" && failed !== undefined && ` · ${failed} of ${questions.length} questions failed`}
      {" · Gate "}{duration(check.durationMs)}</summary>
    <div className="vx-decisions-evidence">
      {check.sourceTurnId && <p>Source turn {check.sourceTurnId}</p>}
      {check.responseTurnId && <p>Response turn {check.responseTurnId}</p>}
      {check.candidateAttemptId && <p>Candidate {check.candidateAttemptId}</p>}
      {check.transferInvocationId && <p>Transfer {check.transferInvocationId}{check.destinationParticipantId && " · To " + check.destinationParticipantId}{check.transferOutcome && " · " + readable(check.transferOutcome)}</p>}
      {!hasTurn && !check.transferInvocationId && <p>Turn unavailable</p>}
      {check.errorCode && <p>{readable(check.errorCode)}</p>}
      {check.checkedText && <p>{check.event === "before_turn" ? "Checked input" : check.outcome === "blocked" ? "Withheld draft" : "Checked candidate"} · {check.checkedText}</p>}
      {model && <p>Reported by {model}</p>}
      {onShowGuardrail && <button type="button" className="vx-decisions-link" onClick={() => onShowGuardrail(check.id)}>
        {hasTurn ? "Show evaluation in conversation" : "Show evaluation in private activity"}</button>}
      {check.missingQuestions ?
        <p>Question details unavailable{check.denied && " under the call’s history permissions"}.</p> : null}
      {questions.length > 0 && <ol className="vx-decisions-list">{questions.map(q =>
        <li key={q.id}><strong>{q.question ?? "Question unavailable"}</strong>
          <p>{readable(q.outcome)} · Required {readable(q.requiredAnswer)} · Answer {q.inferredAnswer ? readable(q.inferredAnswer) : "unavailable"}</p>
          <p>P(Yes) {q.probabilityYes ?? "unavailable"} · Threshold {(q.thresholdHundredths / 100).toFixed(2)}</p>
          {q.feedback && <p>{q.feedbackOrigin === "fallback" ? "Fallback feedback" : "Configured feedback"} · {q.feedback}</p>}
          {q.feedbackDispatched && <p>Feedback sent to model</p>}
        </li>)}</ol>}
      <h4>API attempts</h4>
      {attempts.length > 0 && <ol className="vx-decisions-list">{attempts.map(attempt => <Attempt key={attempt.id} attempt={attempt} />)}</ol>}
      {check.missingAttempts ?
        <p>Some submitted requests have no attempt detail.</p> : attempts.length === 0 && <p>No recorded API attempts.</p>}
    </div>
  </details>;
}

function Timing({ label, summary }: { label: string; summary: DetailGroup["gate"] }) {
  if (!summary) return null;
  return <p>{label} · Median {duration(summary.median)} · p95 {duration(summary.p95)} · {count(summary.count, "measurement")}</p>;
}

export function DecisionsDetails({ checks, group, participantName, id, onShowGuardrail, unlinkedRequests, rewrites }: {
  checks: GuardrailEvaluation[]; unlinkedRequests: number; rewrites: number; group?: DecisionsGroup; participantName?: string; id: string; onShowGuardrail?: (id: string) => void;
}) {
  const totals = decisionTotals(checks);
  return <DecisionsDetailsView {...{ participantName, id, onShowGuardrail, rewrites }}
    totals={{ ...totals, requests: totals.requests + unlinkedRequests,
      retries: unlinkedRequests > 0 ? undefined : totals.retries }} group={group && projectDecisionGroup(group)} />;
}

export function DecisionsDetailsView({ totals, group, participantName, id, onShowGuardrail, rewrites }: {
  totals: ReturnType<typeof decisionTotals>;
  group?: DetailGroup;
  participantName?: string;
  id: string;
  onShowGuardrail?: (id: string) => void;
  rewrites: number;
}) {
  const target = useRef<HTMLElement>(null);
  useEffect(() => { if (group) target.current?.focus(); }, [group?.key]);
  return <section className="vx-decisions-details" aria-label="Decisions detail" id={id}>
    <h2>Decisions</h2>
    <div className="vx-decisions-totals">
      <span>{count(totals.evaluations, "evaluation")}</span><span>{totals.blocked} blocked</span>
      {totals.errors > 0 && <span>{count(totals.errors, "checker error")}</span>}
      {totals.cancelled > 0 && <span>{count(totals.cancelled, "cancellation")}</span>}
      <span>{totals.failed === undefined ? "Question counts unavailable" : count(totals.failed, "failed question")}</span>
      <span>{count(totals.requests, "API request")}</span>
      {totals.retries === undefined ? <span>Retry count unavailable</span> : totals.retries > 0 && <span>{count(totals.retries, "transport retry", "transport retries")}</span>}
      {rewrites > 0 && <span>{count(rewrites, "LLM rewrite")}</span>}
    </div>
    {group && <section ref={target} tabIndex={-1} aria-label={participantName + " · " + group.model}>
      <h3>{participantName} · {group.model}</h3>
      <div className="vx-decisions-counts">{group.events.map(({ key, label, outcomes }) =>
        <p key={key}>{label} · {outcomes.map(([outcome, n]) => n + " " + outcome.replaceAll("_", " ")).join(" · ")}</p>)}
      <Timing label="Gate latency" summary={group.gate} />
      <Timing label="API latency" summary={group.api} />
      </div>
      {group.owners.map(({ owner, totals, entries }) =>
        <section className="vx-decisions-owner" key={owner} aria-label={owner}>
          <h4>{owner}</h4>
          <p>{count(totals.evaluations, "evaluation")} · {count(totals.requests, "API request")}</p>
          {entries.map(check => <Check key={check.id} check={check} onShowGuardrail={onShowGuardrail} />)}
        </section>)}
    </section>}
  </section>;
}
