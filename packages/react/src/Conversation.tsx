import { isTechnicalEvent } from "./conversationFilters.js";
import { useContext, useEffect, useId, useRef, useState, type ReactNode } from "react";
import type {
  ActivityEvent,
  GuardrailEvaluation,
  Message,
  ProtocolEvent,
  ToolCall,
} from "@vxpipe/core";
import type { ConsoleSnapshot } from "./types.js";
import {
  ChevronDown,
  CircleAlert,
  CircleCheck,
  LoaderCircle,
  Wrench,
} from "lucide-react";
import { VariableUpdateCard } from "./VariableUpdateCard.js";
import { Icon } from "./Icon.js";
import type { ConversationFilters } from "./conversationFilters.js";
import {
  TimelineFormatters,
  TimelineTimestamp,
} from "./TimelineTimestamp.js";
import { TurnMetricsTooltip } from "./TurnMetricsTooltip.js";
import { guardrailTimeline, type GuardrailRow } from "./guardrailTimeline.js";
import type { HistoryFilters } from "./historyFilters.js";
import { GuardrailQuestionCard } from "./GuardrailQuestionCard.js";
import { participantDisplayName } from "./participantDisplayName.js";

function MessageText({
  message,
  alignment,
}: {
  message: Message;
  alignment: ConsoleSnapshot["alignment"];
}) {
  const range = alignment !== "unavailable" && message.spokenRange;
  if (
    !range ||
    range.start < 0 ||
    range.end > message.text.length ||
    range.end <= range.start
  )
    return <>{message.text}</>;
  return (
    <>
      {message.text.slice(0, range.start)}
      <mark>{message.text.slice(range.start, range.end)}</mark>
      {message.text.slice(range.end)}
    </>
  );
}

function MessageRow({
  focus = false,
  children,
  privateLabel,
  blocked = false,
  message,
  snapshot,
  theme,
  onSelectParticipant,
}: {
  focus?: boolean;
  children?: ReactNode;
  privateLabel?: string;
  blocked?: boolean;
  message: Message;
  snapshot: ConsoleSnapshot;
  theme: "light" | "dark";
  onSelectParticipant?: (participantId: string) => void;
}) {
  const { clock } = useContext(TimelineFormatters);
  const article = useRef<HTMLElement>(null);
  useEffect(() => {
    if (focus) { article.current?.focus(); article.current?.scrollIntoView({ block: "nearest" }); }
  }, [focus]);
  const person = snapshot.participants.find(
    (item) => item.id === message.participantId,
  );
  const displayName = person ? participantDisplayName(person) : "Unknown speaker";
  const selectParticipant = person
    ? () => onSelectParticipant?.(person.id)
    : undefined;
  return (
    <article ref={article} data-blocked={blocked || undefined} tabIndex={-1} className={`vx-message vx-message-${person?.role ?? "unknown"}`}>
      {person && onSelectParticipant ? (
        <button
          aria-label={`Open ${displayName} participant`}
          className="vx-message-participant vx-message-avatar"
          onClick={selectParticipant}
        >
          <span className={`vx-avatar vx-${person.role}`}>
            {displayName.slice(0, 1)}
          </span>
        </button>
      ) : (
        <span className={`vx-avatar vx-${person?.role ?? "unknown"}`}>
          {displayName.slice(0, 1)}
        </span>
      )}
      <div>
        <header>
          {person && onSelectParticipant ? (
            <button
              aria-label={`Open ${displayName} participant`}
              className="vx-message-participant vx-message-name"
              onClick={selectParticipant}
            >
              {displayName}
            </button>
          ) : (
            <strong>{displayName}</strong>
          )}
          {message.outputPurpose === "backchannel" && (
            <span className="vx-message-purpose">Backchannel</span>
          )}
          {message.state === "streaming" && (
            <span className="vx-streaming" role="img" aria-label="Streaming">
              <i />
              <i />
              <i />
            </span>
          )}
          {!privateLabel && snapshot.metricsEnabled &&
            (message.metrics && message.metrics.length > 0 ? (
              <TurnMetricsTooltip
                metrics={message.metrics}
                speaker={person?.name ?? "Unknown speaker"}
                time={clock.format(new Date(message.occurredAt))}
                theme={theme}
              />
            ) : (
              <button
                className="vx-turn-metrics-button"
                aria-label={`Metrics unavailable for ${person?.name ?? "Unknown speaker"} at ${clock.format(new Date(message.occurredAt))}`}
                title="Metrics unavailable"
                disabled
              >
                <Icon name="metrics" />
              </button>
            ))}
          <TimelineTimestamp occurredAt={message.occurredAt} theme={theme} />
        </header>
        <p>
          <MessageText message={message} alignment={snapshot.alignment} />
        </p>
        {privateLabel && <small>{privateLabel}</small>}
        {children}
        {message.state === "interrupted" && (
          <small>Interrupted · some text may not have been spoken</small>
        )}
      </div>
    </article>
  );
}

const ignoredReasons = {
  opening_playing: "The opening was still playing",
  no_matching_action: "No matching action",
  no_active_participant: "No one was handling the call yet",
  transfer_in_progress: "A transfer was already in progress",
};

function ActivityRow({ event, snapshot, theme, onShowTool, focusRef }: {
  event: ActivityEvent;
  snapshot: ConsoleSnapshot;
  theme: "light" | "dark";
  onShowTool?: (id: string) => void;
  focusRef?: (node: HTMLElement | null) => void;
}) {
  if (event.eventKind === "call_variables_updated" && event.variableUpdate)
    return <VariableUpdateCard update={event.variableUpdate} occurredAt={event.occurredAt} theme={theme} focusRef={focusRef} />;
  const { keypad, trigger } = event;
  function presser(id: string) {
    return id === "caller" ? "Caller" : snapshot.participants.find(p => p.id === id)?.name ?? id;
  }
  if (keypad) {
    const { outcome } = keypad;
    return (
      <article className="vx-keypad" ref={focusRef} tabIndex={-1}>
        <header><strong>Keypad press {keypad.key} by {presser(keypad.pressedBy)}{keypad.ownerName && ` · ${keypad.ownerName}`}</strong>
          <TimelineTimestamp occurredAt={event.occurredAt} theme={theme} />
        </header>
        {outcome.status === "ignored" ? <p>{ignoredReasons[outcome.reason]}</p> :
          <ToolRow tool={{ id: event.id, occurredAt: event.occurredAt, name: outcome.action,
            status: outcome.status === "failed" ? "failed" : "completed" }} theme={theme} keypadOutcome={outcome} />}
      </article>
    );
  }
  const tool = trigger?.type === "model" && snapshot.toolCalls.find(t =>
    trigger.conversationItemId === undefined ? t.toolCallId === trigger.toolCallId : t.id === trigger.conversationItemId);
  return (
    <div className="vx-timeline-activity">
      <Icon name="event" />
      <span>{event.text}
        {trigger && <span className="vx-transfer-trigger">{trigger.type === "dtmf"
          ? `Keypad: Key ${trigger.key} pressed by ${presser(trigger.pressedBy)}`
          : trigger.type === "entry"
            ? trigger.reason === "key_wait_elapsed"
              ? "Entry: no key pressed"
              : "Entry: opening finished"
          : tool && onShowTool ? <button className="vx-history-link" onClick={() => onShowTool(tool.id)}>Agent tool call</button>
          : "Agent tool call"}</span>}
      </span>
      <TimelineTimestamp occurredAt={event.occurredAt} theme={theme} />
    </div>
  );
}

function ToolRow({
  tool,
  theme,
  children,
  allowDetails = true,
  keypadOutcome,
  focusRef,
}: {
  tool: ToolCall;
  children?: ReactNode;
  allowDetails?: boolean;
  keypadOutcome?: Exclude<NonNullable<ActivityEvent["keypad"]>["outcome"], { status: "ignored" }>;
  focusRef?: (node: HTMLElement | null) => void;
  theme: "light" | "dark";
}) {
  const [expanded, setExpanded] = useState(false);
  const requestAvailable = tool.request !== undefined;
  const responseAvailable =
    tool.response !== undefined || tool.responseStatus !== undefined;
  const hasDetails = allowDetails && (requestAvailable || responseAvailable);
  const [detail, setDetail] = useState<"request" | "response">(
    requestAvailable ? "request" : "response",
  );
  const detailsId = useId();
  const statusLabel =
    tool.status === "pending"
      ? "Pending"
      : tool.status === "completed"
        ? "Completed"
        : "Error";
  const StatusIcon =
    tool.status === "pending"
      ? LoaderCircle
      : tool.status === "completed"
        ? CircleCheck
        : CircleAlert;

  const summary = (
    <>
      <Wrench aria-hidden="true" />
      <strong>{tool.name}</strong>
      {hasDetails && (
        <ChevronDown className="vx-tool-chevron" aria-hidden="true" />
      )}
      <span
        className={`vx-tool-status vx-tool-${tool.status}`}
        role="img"
        aria-hidden={keypadOutcome ? true : undefined}
        aria-label={statusLabel}
        title={statusLabel}
      >
        <StatusIcon aria-hidden="true" />
      </span>
      {keypadOutcome ? <span>{tool.status === "failed" ? "Failed" : "Completed"}</span> :
        <TimelineTimestamp occurredAt={tool.occurredAt} theme={theme} />}
    </>
  );

  return (
    <div className="vx-timeline-tool" ref={focusRef} tabIndex={-1}>
      {hasDetails ? (
        <button
          className="vx-tool-summary"
          aria-expanded={expanded}
          aria-label={`${expanded ? "Hide" : "Show"} details for ${tool.name}`}
          onClick={() => setExpanded((current) => !current)}
        >
          {summary}
        </button>
      ) : (
        <div className="vx-tool-summary">{summary}</div>
      )}
      {keypadOutcome?.status === "failed" && <p className="vx-keypad-failure">{keypadOutcome.reason}</p>}
      {hasDetails && expanded && (
        <div className="vx-tool-details">
          <div className="vx-tool-detail-tabs" role="tablist" aria-label={`${tool.name} details`}>
            {requestAvailable && (
              <button
                id={`${detailsId}-request-tab`}
                role="tab"
                aria-selected={detail === "request"}
                aria-controls={`${detailsId}-panel`}
                onClick={() => setDetail("request")}
              >
                Request
              </button>
            )}
            {responseAvailable && (
              <button
                id={`${detailsId}-response-tab`}
                role="tab"
                aria-label="Response"
                aria-selected={detail === "response"}
                aria-controls={`${detailsId}-panel`}
                onClick={() => setDetail("response")}
              >
                Response
                {tool.responseStatus !== undefined && (
                  <span
                    className={`vx-tool-http-status ${
                      tool.responseStatus >= 200 && tool.responseStatus < 400
                        ? "vx-tool-http-success"
                        : tool.responseStatus >= 400
                          ? "vx-tool-http-error"
                          : ""
                    }`}
                    aria-hidden="true"
                    title={`HTTP ${tool.responseStatus}`}
                  >
                    {tool.responseStatus}
                  </span>
                )}
              </button>
            )}
          </div>
          <section
            id={`${detailsId}-panel`}
            role="tabpanel"
            aria-labelledby={`${detailsId}-${detail}-tab`}
          >
            {detail === "request" &&
              (tool.request === null ? (
                <p className="vx-tool-empty">No request arguments.</p>
              ) : (
                <pre>{JSON.stringify(tool.request, null, 2)}</pre>
              ))}
            {detail === "response" &&
              (tool.response === null || tool.response === undefined ? (
                <p className="vx-tool-empty">No response body.</p>
              ) : (
                <pre>{JSON.stringify(tool.response, null, 2)}</pre>
              ))}
          </section>
        </div>
      )}
      {children}
    </div>
  );
}

function LogRow({
  event,
  theme,
}: {
  event: ProtocolEvent;
  theme: "light" | "dark";
}) {
  return (
    <details className="vx-timeline-log">
      <summary>
        <span className={`vx-direction vx-${event.direction}`}>
          {event.direction === "in" ? "RX" : "TX"}
        </span>
        <strong>{event.type}</strong>
        <span>{event.summary}</span>
        <TimelineTimestamp occurredAt={event.occurredAt} theme={theme} />
      </summary>
      <pre>{JSON.stringify(event.details, null, 2)}</pre>
    </details>
  );
}

type TimelineItem =
  | { kind: "messages"; id: string; occurredAt: string; value: Message }
  | { kind: "events"; id: string; occurredAt: string; value: ActivityEvent }
  | { kind: "tools"; id: string; occurredAt: string; value: ToolCall }
  | { kind: "guardrails"; id: string; occurredAt: string; value: GuardrailRow }
  | { kind: "logs"; id: string; occurredAt: string; value: ProtocolEvent };

function timeline(
  snapshot: ConsoleSnapshot,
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

export function Conversation({
  focusMessageId,
  focusItem,
  onShowTool,
  focusEvaluationId,
  historyFilters,
  showAllHistory,
  filters,
  snapshot,
  theme = "dark",
  onSelectParticipant,
}: {
  focusMessageId?: string;
  focusItem?: {kind: "tools" | "events"; id: string};
  onShowTool?: (id: string) => void;
  focusEvaluationId?: string;
  historyFilters?: HistoryFilters;
  showAllHistory?: () => void;
  filters: ConversationFilters;
  snapshot: ConsoleSnapshot;
  theme?: "light" | "dark";
  onSelectParticipant?: (participantId: string) => void;
}) {
  const projected = historyFilters && guardrailTimeline(snapshot.guardrails ?? [], snapshot.messages, snapshot.toolCalls, historyFilters);
  const items = timeline(snapshot, filters, projected?.privateRows ?? [], projected?.withheldTools ?? new Set());
  const checksOn = (item: TimelineItem) =>
    item.kind === "guardrails" ? item.value.checks : item.kind === "messages" ? projected?.messageChecks.get(item.id) :
      item.kind === "tools" ? projected?.toolChecks.get(item.id) : undefined;
  const showAgent = new Set(snapshot.guardrails?.map(c => c.participantId)).size > 1;
  function cards(checks: GuardrailEvaluation[] = [], candidateWithheld = false) {
    return checks.map(check => {
      const agent = snapshot.participants.find(p => p.id === check.participantId);
      return <GuardrailQuestionCard key={check.id} check={check} candidateWithheld={candidateWithheld} focus={focusEvaluationId === check.id}
        agent={agent ? participantDisplayName(agent) : check.participantId} showAgent={showAgent} all={historyFilters?.guardrails === "All"} />;
    });
  }

  const focusNode = useRef<HTMLElement | null>(null);
  useEffect(() => {
    focusNode.current?.focus();
    focusNode.current?.scrollIntoView({ block: "nearest" });
  }, [focusItem]);

  // A live viewer follows new items until they explicitly browse an older page.
  const [requestedPage, setPage] = useState<number | null>(() => {
    const target = items.findIndex(item => (item.kind === focusItem?.kind && item.id === focusItem.id) ||
      (item.kind === "messages" && item.id === focusMessageId) ||
      (focusEvaluationId !== undefined && checksOn(item)?.some(c => c.id === focusEvaluationId)));
    return target >= 0 ? Math.floor(target / 100) : snapshot.state === "connected" ? null : 0;
  });
  const [hasConnected, setHasConnected] = useState(snapshot.state === "connected");
  if (!hasConnected && snapshot.state === "connected") {
    setHasConnected(true);
    setPage(null);
  }
  const pageSize = 100;
  const pages = Math.max(1, Math.ceil(items.length / pageSize));
  const page = requestedPage === null ? pages - 1 : Math.min(requestedPage, pages - 1);
  const visibleItems = items.slice(page * pageSize, (page + 1) * pageSize);

  return (
    <section className="vx-conversation" aria-label="Conversation">
      <div className="vx-transcript">
        {pages > 1 && <nav className="vx-timeline-pages" aria-label="Conversation pages">
          <button type="button" aria-label="Previous conversation page" disabled={page === 0}
            onClick={() => setPage(page - 1)}>Previous</button>
          <span role="status">Page {page + 1} of {pages}</span>
          <button type="button" aria-label="Next conversation page" disabled={page === pages - 1}
            onClick={() => setPage(snapshot.state === "connected" && page + 1 === pages - 1 ? null : page + 1)}>Next</button>
        </nav>}
        {items.length === 0 && (
          <div className="vx-empty">
            <h2>
              {historyFilters ? "No matching history" : snapshot.state === "connected"
                ? "No conversation items"
                : "No call active"}
            </h2>
            {showAllHistory && <button type="button" onClick={showAllHistory}>Show all history</button>}
          </div>
        )}
        {visibleItems.map((item) => {
          const checks = checksOn(item) ?? [];
          if (item.kind === "guardrails") {
            const row = item.value;
            const tools = row.tools.map(tool => <div key={tool.id} className="vx-guardrail-tool">
              <Wrench aria-hidden="true" size={14} /> <strong>{tool.requestedDestination ? "Transfer to " + tool.requestedDestination : tool.name}</strong>
              {row.blocked && <> · Not run</>}
            </div>);
            if (row.text) {
              return <MessageRow key={row.id} message={{id: row.id, participantId: row.participantId, text: row.text,
                occurredAt: row.occurredAt, state: "final"}} snapshot={snapshot} theme={theme} onSelectParticipant={onSelectParticipant}
                privateLabel={row.label} blocked={row.blocked}>{tools}{cards(checks, row.candidateWithheld)}</MessageRow>;
            }
            const agent = snapshot.participants.find(p => p.id === row.participantId);
            return <section key={row.id} className="vx-guardrail-activity" data-blocked={row.blocked || undefined}>
              <header><strong>{agent ? participantDisplayName(agent) : row.participantId}</strong> · {row.label}
                <TimelineTimestamp occurredAt={row.occurredAt} theme={theme}/></header>
              {tools}{cards(checks, row.candidateWithheld)}
            </section>;
          }
          if (item.kind === "messages")
            return (
              <MessageRow
                key={`message-${item.id}`}
                focus={item.id === focusMessageId}
                message={item.value}
                snapshot={snapshot}
                theme={theme}
                onSelectParticipant={onSelectParticipant}
                blocked={checks.some(c => c.outcome === "blocked")}
              >{cards(checks)}</MessageRow>
            );
          if (item.kind === "events")
            return (
              <ActivityRow
                key={`event-${item.id}`}
                event={item.value}
                snapshot={snapshot}
                onShowTool={onShowTool}
                focusRef={focusItem?.kind === "events" && focusItem.id === item.id ? node => { focusNode.current = node; } : undefined}
                theme={theme}
              />
            );
          if (item.kind === "tools")
            return (
              <ToolRow focusRef={focusItem?.kind === "tools" && focusItem.id === item.id ? node => { focusNode.current = node; } : undefined} key={`tool-${item.id}`} tool={item.value} theme={theme} allowDetails={!historyFilters || historyFilters.tools === "With details"}>{cards(checks)}</ToolRow>
            );
          return (
            <LogRow key={`log-${item.id}`} event={item.value} theme={theme} />
          );
        })}
      </div>
    </section>
  );
}
