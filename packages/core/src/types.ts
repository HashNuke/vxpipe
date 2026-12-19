/** Public presentation types shared by Core adapters and React components. */
export interface Participant {
  id: string;
  name: string;
  role: "caller" | "agent" | "human";
  state: "inactive" | "listening" | "speaking" | "left";
  description: string | null;
  connection?: ParticipantConnection;
  capabilities: readonly ParticipantCapability[];
  systemPrompt: string | null;
  transferPolicies: readonly ParticipantTransferPolicy[];
  tools: readonly ParticipantTool[];
}

export type ParticipantConnection =
  | { kind: "webrtc" }
  | { kind: "phone"; phoneNumber: string; sipUri?: string; callerIdName?: string }
  | { kind: "sip"; sipUri: string; callerIdName?: string };

export interface ParticipantCapability {
  name: string;
  provider: string;
  model?: string;
}

export interface ParticipantTransferPolicy {
  name: string;
  description: string;
}

export interface ParticipantTool {
  name: string;
  description: string;
}

export interface Message {
  id: string;
  /** Canonical turn reference when retained by the authorized inspection. */
  turnId?: string;
  participantId: string;
  text: string;
  /** UTC RFC 3339 instant when this item occurred. */
  occurredAt: string;
  state: "final" | "streaming" | "interrupted";
  /** Input-time mode or output intent; independent of current media state. */
  agentMode?: "speaker" | "listener";
  /** Runtime-projected output purpose; omitted for participant input and legacy records. */
  outputPurpose?: "main_response" | "backchannel";
  /** Offset into authorized mixed playback for an archived spoken turn. */
  recordingOffsetMs?: number;
  spokenRange?: { start: number; end: number };
  metrics?: readonly Metric[];
}

export interface ProtocolEvent {
  id: string;
  protocol: string;
  type: string;
  direction: "in" | "out";
  /** UTC RFC 3339 instant when this item occurred. */
  occurredAt: string;
  summary: string;
  details: Readonly<Record<string, unknown>>;
}

type KeypadOutcome =
  | { status: "ignored"; reason: "no_matching_action" | "no_active_participant" | "opening_playing" | "transfer_in_progress" }
  | { status: "applied"; action: string }
  | { status: "failed"; action: string; reason: string };

export type VariableUpdate = {
  eventId: string;
  globalRevision: number;
  changes: Readonly<Record<string, readonly { path: readonly string[]; value: JsonValue }[]>>;
} & (
  | { source: "api" }
  | { source: "data_request"; requestId: string; success?: boolean; decisionCleared?: true }
);

export interface ActivityEvent {
  variableUpdate?: VariableUpdate;
  keypad?: { ownerName?: string; key: string; pressedBy: string; eventId: string; outcome: KeypadOutcome };
  trigger?:
    | { type: "model"; toolCallId: string; conversationItemId?: string | null }
    | { type: "entry"; reason: "opening_completed" | "key_wait_elapsed" }
    | { type: "dtmf"; key: string; pressedBy: string; eventId: string };
  /** Canonical archive kind; absent in legacy snapshots. Never infer from display text. */
  eventKind?: string;
  id: string;
  /** UTC RFC 3339 instant when this item occurred. */
  occurredAt: string;
  text: string;
  kind: "call" | "participant" | "transfer";
}

export interface ToolCall {
  id: string;
  /** Provider call reference scoped to this participant, activation and command. */
  toolCallId?: string;
  participantId?: string;
  activationId?: string;
  commandId?: string;
  /** UTC RFC 3339 instant when this item occurred. */
  occurredAt: string;
  name: string;
  status: "pending" | "completed" | "failed";
  request?: JsonValue;
  response?: JsonValue;
  responseStatus?: number;
}

export interface Metric {
  toolCallId?: string;
  activationId?: string;
  attemptId?: string;
  turnId?: string;
  label: string;
  value: number | null;
  unit: string;
  source: string;
  description: string;
  scope: MetricScope;
}

export type MetricScope =
  | { kind: "room" }
  | { kind: "room-capability"; capability: string }
  | { kind: "participant"; participantId: string }
  | {
      kind: "participant-capability";
      participantId: string;
      capability: string;
    };

export type JsonValue =
  | string
  | number
  | boolean
  | null
  | readonly JsonValue[]
  | { readonly [key: string]: JsonValue };

export interface VariableSetter {
  source: "dtmf" | "model" | "data_request" | "api";
  eventId: string;
  conversationItemId: string | null;
}

export interface VariableSection {
  /** All declared leaf paths when writer history is available, including unfilled properties. */
  properties?: readonly { path: readonly string[]; lastSetter: VariableSetter | null }[];
  revision: number;
  value: JsonValue;
}

export interface VariableSnapshot {
  source?: VariableSetter["source"];
  eventId?: string;
  revision: number;
  sections: Readonly<Record<string, VariableSection>>;
}
