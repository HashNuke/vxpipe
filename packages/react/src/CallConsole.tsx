import { AudioQuality, type CallAudioQuality } from "./AudioQuality.js";
import {
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
  type CSSProperties,
  type ReactNode,
} from "react";
import type {
  CallConsoleController,
  CallDetailsSnapshot,
  LocalSessionSnapshot,
  VariableSetter,
} from "@vxpipe/core";
import { PhoneCall, PhoneOff } from "lucide-react";
import { ParticipantPicker, Participants } from "./Participants.js";
import { ParticipantDetails } from "./ParticipantDetails.js";
import { ConversationHistoryFilters } from "./ConversationHistoryFilters.js";
import { allHistoryFilters, conversationVisibility, defaultHistoryFilters, type HistoryFilters } from "./historyFilters.js";
import { messageDecisionMetrics } from "./decisionsMetrics.js";
import { revealGuardrail } from "./guardrailTimeline.js";
import { variableUpdateLabel } from "./VariableUpdateCard.js";
import { Conversation, type RecordingTargetForMessage } from "./Conversation.js";
import { ConversationFilterControls } from "./ConversationFilterControls.js";
import {
  defaultConversationFilters,
  type ConversationFilter,
} from "./conversationFilters.js";
import { Composer } from "./Composer.js";
import { DeviceControls } from "./DeviceControls.js";
import { Metrics } from "./Metrics.js";
import type { ConsoleSnapshot } from "./types.js";
import { Variables } from "./Variables.js";

import { TimelineFormatters, timelineFormatters } from "./TimelineTimestamp.js";

type Tab = "chat" | "variables" | "metrics" | "audioQuality" | "participants";

const detachedSession: LocalSessionSnapshot = {
  connectionState: "ready",
  alignment: "unavailable",
  microphone: "off",
  speakerMuted: false,
  inputDevice: "",
  outputDevice: "",
  devices: { inputs: [], outputs: [], outputSelection: false },
};
const subscribeDetached = () => () => undefined;
const getDetachedSession = () => detachedSession;

function formatDuration(durationMs: number | null) {
  if (durationMs === null) return null;
  const seconds = Math.max(0, Math.floor(durationMs / 1_000));
  const minutes = Math.floor(seconds / 60);
  return `${String(minutes).padStart(2, "0")}:${String(seconds % 60).padStart(2, "0")}`;
}

function consoleSnapshot(
  details: CallDetailsSnapshot,
  local: LocalSessionSnapshot,
  attached: boolean,
): ConsoleSnapshot {
  const messages = [];
  const activities = [];
  const toolCalls = [];
  const events = [];
  for (const entity of details.timeline) {
    if (entity.kind === "message") messages.push(entity.value);
    if (entity.kind === "activity") activities.push(entity.value);
    if (entity.kind === "tool-call") toolCalls.push(entity.value);
    if (entity.kind === "protocol-event") events.push(entity.value);
  }
  const state =
    details.call.state === "failed" || local.connectionState === "failed"
      ? "failed"
      : details.call.state === "ended"
        ? "ended"
        : attached && local.connectionState === "connected"
          ? "connected"
          : "ready";
  const alignment = attached
    ? local.alignment
    : messages.some((message) => message.spokenRange)
      ? "word"
      : "unavailable";

  const guardrails = details.guardrails?.map(entity => entity.value);
  return {
    guardrails,
    timelineOrder: details.timeline.map((entity) => `${entity.kind}:${entity.value.id}`),
    callId: details.call.id,
    state,
    duration: formatDuration(details.call.durationMs),
    participants: details.participants.map((participant) => participant.value),
    messages: guardrails?.length && details.metricsAvailability.state === "available"
      ? messageDecisionMetrics(messages, guardrails, details.metrics) : messages,
    activities,
    toolCalls,
    events,
    metrics: details.metrics.map((metric) => metric.value),
    metricsEnabled: details.metrics.length > 0,
    metricsAvailability: details.metricsAvailability.state,
    variables:
      details.variables.state === "available" ? details.variables.value : null,
    alignment,
    microphone: local.microphone,
    speakerMuted: local.speakerMuted,
    inputDevice: local.inputDevice,
    outputDevice: local.outputDevice,
    devices: local.devices,
    notice: local.notice,
  };
}

function defaultParticipantId(snapshot: ConsoleSnapshot) {
  return (
    snapshot.participants.find((participant) => participant.role === "agent")?.id ??
    snapshot.participants[0]?.id ??
    null
  );
}

export interface CallConsoleProps {
  timeZone?: string;
  controller: CallConsoleController;
  header?: ReactNode;
  headerVisibility?: "always" | "desktop";
  headerContext?: ReactNode;
  /** Return a seek action only for spoken messages with verified recording offsets. */
  recordingTarget?: RecordingTargetForMessage;
  audioQuality?: CallAudioQuality;
  initialTab?: Tab;
  inspectConversation?: boolean;
  initialHistoryFilters?: Partial<HistoryFilters>;
  layout?: "contained" | "fill";
  theme?: "light" | "dark";
  maxHeight?: CSSProperties["maxHeight"];
}

type ShowActivity = (kind: "tools" | "events", id: string) => void;
type ConsoleAction = {
  label: string;
  connected: boolean;
  pending: boolean;
  run: (onRestart: (participantId: string | null) => void) => void;
};

export function CallConsole({ controller, ...props }: CallConsoleProps) {
  const details = useSyncExternalStore(
    controller.details.subscribe,
    controller.details.getSnapshot,
    controller.details.getSnapshot,
  );
  const live = controller.live;
  const local = useSyncExternalStore(
    live?.subscribe ?? subscribeDetached,
    live?.getSnapshot ?? getDetachedSession,
    live?.getSnapshot ?? getDetachedSession,
  );
  const snapshot = consoleSnapshot(details, local, live !== undefined);
  const [error, setError] = useState("");
  const [pending, setPending] = useState(false);
  const connected = live !== undefined && local.connectionState === "connected";
  const ended = details.call.state === "ended" || details.call.state === "failed";
  const act = async (onRestart: (participantId: string | null) => void) => {
    if (!live) return;
    setError("");
    setPending(true);
    try {
      if (connected) await live.disconnect();
      else {
        await live.connect();
        if (ended) {
          const nextDetails = controller.details.getSnapshot();
          const nextSnapshot = consoleSnapshot(
            nextDetails,
            live.getSnapshot(),
            true,
          );
          onRestart(defaultParticipantId(nextSnapshot));
        }
      }
    } catch {
      setError(
        "Couldn't change the call connection. Check its status before trying again.",
      );
    } finally {
      setPending(false);
    }
  };
  const status = connected
    ? "Connected"
    : details.call.state === "ended"
      ? details.call.terminalReason === "no_key_pressed"
        ? "Call ended: no key pressed"
        : "Call ended"
      : details.call.state === "failed"
        ? "Connection failed"
        : details.call.state === "running"
          ? "In progress"
          : "Ready";
  function resolveSetter(showActivity: ShowActivity, setter: VariableSetter, section: string, path: readonly string[]) {
    const id = setter.conversationItemId;
    if (id === null) return;
    if (setter.source === "model") {
      const tool = snapshot.toolCalls.find(item => item.id === id);
      if (!tool) return;
      const agent = snapshot.participants.find(person => person.id === tool.participantId);
      return { label: `${agent?.name ?? "Agent"} tool call`, show: () => showActivity("tools", id) };
    }
    const activity = snapshot.activities.find(item => item.id === id);
    if (setter.source === "data_request" || setter.source === "api") {
      const update = activity?.variableUpdate;
      if (activity?.eventKind !== "call_variables_updated" || update?.source !== setter.source ||
          update.eventId !== setter.eventId || !Object.hasOwn(update.changes, section)) return;
      const changed = update.changes[section]?.some(field =>
        field.path.length === path.length && field.path.every((part, index) => part === path[index]));
      if (!changed) return;
      return { label: variableUpdateLabel(update), show: () => showActivity("events", id) };
    }
    const keypad = activity?.keypad;
    if (!keypad) return;
    const person = snapshot.participants.find(person => person.id === keypad.pressedBy);
    const name = keypad.pressedBy === "caller" ? "Caller" : person?.name ?? keypad.pressedBy;
    return { label: `Keypad press ${keypad.key} by ${name}`, show: () => showActivity("events", id) };
  }

  const label = pending ? "Please wait" : connected ? "Leave call" : ended ? "Call" : "Start call";
  return (
    <CallConsoleView
      {...props}
      snapshot={snapshot}
      status={status}
      error={error}
      action={live ? { label, connected, pending, run: act } : undefined}
      audioQuality={props.audioQuality ?? details.audioQuality}
      audioQualityUnavailable={details.audioQualityUnavailable}
      inspectConversation={props.inspectConversation || details.guardrails !== undefined}
      resolveSetter={resolveSetter}
      devices={live && <DeviceControls snapshot={snapshot} controls={live} theme={props.theme} />}
      composer={live && <Composer controls={live} disabled={!connected} />}
      metrics={({ onShowGuardrail, onTranscript }) => (
        <Metrics snapshot={snapshot} theme={props.theme ?? "dark"} onShowGuardrail={onShowGuardrail}
          latency={controller.latency && {
            loader: controller.latency,
            live: details.call.state === "running" || details.call.state === "admitting",
            onTranscript,
          }} />
      )}
    />
  );
}

type ConsoleViewProps = Omit<CallConsoleProps, "controller"> & {
  snapshot: ConsoleSnapshot;
  status: string;
  error?: string;
  action?: ConsoleAction;
  audioQualityUnavailable?: boolean;
  devices?: ReactNode;
  composer?: ReactNode;
  resolveSetter?: (show: ShowActivity, setter: VariableSetter, section: string, path: readonly string[]) =>
    { label: string; show: () => void } | undefined;
  metrics: (actions: {
    onShowGuardrail: (id: string) => void;
    onTranscript: (messageId: string) => void;
  }) => ReactNode;
};

export function CallConsoleView({
  timeZone,
  snapshot, status, error, action, audioQualityUnavailable, devices, composer, resolveSetter, metrics,
  header,
  headerVisibility = "always",
  headerContext,
  recordingTarget,
  audioQuality,
  initialTab = "chat",
  inspectConversation: inspection = false,
  initialHistoryFilters,
  layout = "contained",
  theme = "dark",
  maxHeight,
}: ConsoleViewProps) {
  const formatters = useMemo(() => timelineFormatters(timeZone), [timeZone]);
  const historyDefaults = {...defaultHistoryFilters, ...initialHistoryFilters};
  const [historyFilters, setHistoryFilters] = useState(historyDefaults);
  const [activityTarget, setActivityTarget] = useState<{callId: string; kind: "events" | "tools"; id: string; visit: number} | null>(null);
  function showActivity(kind: "events" | "tools", id: string) {
    setHistoryFilters(current => current[kind] !== "Hide" ? current : {
      ...current, [kind]: kind === "events" ? "Call events" : "Only calls",
    });
    setConversationFilters(current => ({ ...current, [kind]: true }));
    setTranscriptTarget(null);
    setEvaluationTarget(null);
    setActivityTarget(current => ({ callId: snapshot.callId, kind, id, visit: (current?.visit ?? 0) + 1 }));
    setTab("chat");
  }
  const [evaluationTarget, setEvaluationTarget] = useState<{callId: string; id: string} | null>(null);
  const [requestedTab, setTab] = useState<Tab>(initialTab);
  const quality = audioQuality?.callId === snapshot.callId && audioQuality.legs.length ? audioQuality : undefined;
  const showQuality = quality && historyFilters.audioQuality !== "Hide";
  const tab = requestedTab === "audioQuality" && !showQuality ? "chat" : requestedTab;
  const [transcriptTarget, setTranscriptTarget] = useState<{ callId: string | null; messageId: string } | null>(null);
  const [selectedParticipantId, setSelectedParticipantId] = useState<string | null>(
    defaultParticipantId(snapshot),
  );
  const [runRevision, setRunRevision] = useState(0);
  const [conversationFilters, setConversationFilters] = useState({
    ...defaultConversationFilters,
  });
  const participantsTabRef = useRef<HTMLButtonElement>(null);
  const selectedParticipant =
    snapshot.participants.find(
      (participant) => participant.id === selectedParticipantId,
    ) ??
    snapshot.participants[0] ??
    null;
  const selectParticipant = (participantId: string) => {
    setSelectedParticipantId(participantId);
    setTab("participants");
    participantsTabRef.current?.focus();
  };
  function restart(participantId: string | null) {
    setTab("chat");
    setConversationFilters({ ...defaultConversationFilters });
    setHistoryFilters(historyDefaults);
    setEvaluationTarget(null);
    setSelectedParticipantId(participantId);
    setRunRevision(revision => revision + 1);
  }
  const toggleConversationFilter = (filter: ConversationFilter) =>
    setConversationFilters((current) => ({
      ...current,
      [filter]: !current[filter],
    }));

  return (
    <div
      className={`vx-console ${layout === "fill" ? "vx-console-fill" : ""}`}
      data-vx-theme={theme}
      style={{ maxHeight }}
    >
      {header ? (
        <div
          className={`vx-console-header ${
            headerVisibility === "desktop" ? "vx-console-header-desktop" : ""
          }`}
        >
          {header}
        </div>
      ) : null}
      <header className="vx-call-header">
        <div className="vx-call-context">{headerContext}</div>
        <div className="vx-call-toolbar">
          <span className={`vx-call-state vx-state-${snapshot.state}`}>
            <i />
            {status}
          </span>
          {devices}
          <time>{snapshot.duration ?? "—"}</time>
          {action ? (
            <button
              aria-label={action.label}
              className={`vx-button ${action.connected ? "vx-leave" : "vx-primary"}`}
              disabled={action.pending}
              onClick={() => action.run(restart)}
            >
              {action.connected ? <PhoneOff aria-hidden="true" /> : <PhoneCall aria-hidden="true" />}
              <span className="vx-call-action-label">{action.label}</span>
            </button>
          ) : null}
        </div>
      </header>
      {error && (
        <p className="vx-error vx-notice" role="alert">
          {error}
        </p>
      )}
      {audioQualityUnavailable && !quality && historyFilters.audioQuality !== "Hide" && (
        <p className="vx-notice" role="status">Audio quality measurements could not be loaded.</p>
      )}
      {snapshot.notice && (
        <p className="vx-notice" role="status">
          {snapshot.notice}
        </p>
      )}
      <div className="vx-workspace" key={runRevision}>
        <Participants
          participants={snapshot.participants}
          selectedParticipantId={selectedParticipant?.id ?? null}
          onSelect={selectParticipant}
        />
        <main className="vx-main">
          <nav className="vx-tabs" aria-label="Call views">
            <div className="vx-tab-list">
              {(["chat", "variables", "metrics", "audioQuality", "participants"] as const).filter(item => item !== "audioQuality" || showQuality).map((item) => (
                <button
                  className={tab === item ? "vx-tab-active" : ""}
                  aria-current={tab === item ? "page" : undefined}
                  key={item}
                  onClick={() => { setTranscriptTarget(null); setEvaluationTarget(null); setActivityTarget(null); setTab(item); }}
                  ref={item === "participants" ? participantsTabRef : undefined}
                >
                  {item === "chat"
                    ? "Conversation"
                    : item === "audioQuality" ? "Audio Quality" : item[0].toUpperCase() + item.slice(1)}
                </button>
              ))}
            </div>
            {tab === "chat" && inspection ? <ConversationHistoryFilters hasAudioQuality={!!quality} filters={historyFilters} defaults={historyDefaults} change={setHistoryFilters} theme={theme} /> : tab === "chat" ? (
              <ConversationFilterControls
                filters={conversationFilters}
                onReset={() =>
                  setConversationFilters({ ...defaultConversationFilters })
                }
                onToggle={toggleConversationFilter}
                theme={theme}
              />
            ) : null}
          </nav>
          {tab === "chat" && (
            <TimelineFormatters.Provider value={formatters}>
              <Conversation
                observer={inspection && !action}
                recordingTarget={recordingTarget}
                key={activityTarget?.visit}
                focusItem={activityTarget?.callId === snapshot.callId ? activityTarget : undefined}
                onShowTool={id => showActivity("tools", id)}
                focusMessageId={transcriptTarget?.callId === snapshot.callId ? transcriptTarget?.messageId : undefined}
                focusEvaluationId={evaluationTarget?.callId === snapshot.callId ? evaluationTarget.id : undefined}
                filters={inspection ? conversationVisibility(historyFilters) : conversationFilters}
                historyFilters={inspection ? historyFilters : undefined}
                showAllHistory={inspection ? () => setHistoryFilters(allHistoryFilters) : undefined}
                snapshot={snapshot}
                theme={theme}
                onSelectParticipant={selectParticipant}
              />
            </TimelineFormatters.Provider>
          )}
          {tab === "variables" && <Variables snapshot={snapshot.variables} resolveSetter={(...args) => resolveSetter?.(showActivity, ...args)} />}
          {tab === "audioQuality" && quality && <AudioQuality quality={quality} />}
          {tab === "metrics" && <div className="vx-call-metrics" key={snapshot.callId}>
            {metrics({
              onShowGuardrail: id => {
                const check = snapshot.guardrails?.find(value => value.id === id);
                if (!check) return;
                setHistoryFilters(current => revealGuardrail(current, check));
                setEvaluationTarget({callId: snapshot.callId, id});
                setTranscriptTarget(null);
                setTab("chat");
              },
              onTranscript: messageId => {
                setEvaluationTarget(null);
                setHistoryFilters(current => ({...current, messages: "Show"}));
                setTranscriptTarget({ callId: snapshot.callId, messageId });
                setConversationFilters(current => ({ ...current, messages: true }));
                setTab("chat");
              },
            })}
          </div>}
          {tab === "participants" && (
            <div className="vx-participant-view">
              <ParticipantPicker
                participants={snapshot.participants}
                selectedParticipantId={selectedParticipant?.id ?? null}
                onSelect={selectParticipant}
              />
              <ParticipantDetails participant={selectedParticipant} />
            </div>
          )}
          {tab === "chat" && composer}
        </main>
      </div>
    </div>
  );
}
