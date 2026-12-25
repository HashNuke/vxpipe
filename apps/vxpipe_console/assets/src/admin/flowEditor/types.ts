import type { KeypadActions } from "./keypad-actions";
import type { CatalogCapability } from "../modelCatalog";

// Large integers are bigint in memory; source-json preserves their JSON number encoding.
export type JsonValue = null | boolean | number | bigint | string | JsonValue[] | { [key: string]: JsonValue };
export type JsonObject = { [key: string]: JsonValue };
export type CapabilitySelection = {
  /** Read compatibility for saved model-specific hints. */
  languages?: string[];
  provider: string;
  model: string;
  credential_name?: string;
  options?: JsonObject;
  provider_options?: JsonObject;
  vad?: boolean;
};
export type Capabilities = Partial<Record<CatalogCapability, CapabilitySelection>>;
export type CallerId = { type: "incoming_number" } | { type: "number"; number: string };
export type Connection = {
  ring_timeout_ms?: number;
  sip_credential_id?: string;
  connection_type?: "sip";
  service: string;
  mode: "receive" | "dial";
  admission?: "start_call" | "transfer";
  number?: string;
  number_from_variable?: { section: string; variable: string };
  caller_id?: CallerId;
};
export type FirstMessage = { mode: "wait_for_input" | "agent_speaks_first" } | { mode: "fixed_text"; text: string };
type LegacyFirstMessage = { mode: "generated" } | { mode: "fixed"; text: string };
export type TransferHistory =
  | { mode: "fresh" | "all_spoken" | "selected" }
  | { mode: "last_n_spoken"; turns: number };
export type DataRequestSettings = {
  url: string;
  timeout_seconds: number;
  retry_limit: number;
  retry_mode?: "automatic" | "agent";
  success_field: { section: string; variable: string };
  export_approved?: boolean;
  evidence_sections?: string[];
  protected_transfers: string[];
  protected_tools?: string[];
};
export type ToolSelection = {
  settings?: DataRequestSettings;
  type: "host" | "mcp" | "platform";
  tool: string;
  integration?: string;
  conversation_mode?: "blocking" | "non_blocking";
};
export type MediaPolicy = {
  audio_routes?: Record<string, string[]>;
  transcript_routes?: Record<string, string[]>;
  record_audio?: boolean;
  save_transcripts?: boolean;
};
export type VariablePermission = ["read"] | ["read", "write"] | ["write", "read"];
export type ParticipantBase = {
  /** Actions keyed by relative presser, then by DTMF digit. */
  keypad_actions?: KeypadActions;
  name?: string;
  description?: string | null;
  capabilities?: Capabilities;
  while_present?: MediaPolicy;
};
export type HumanParticipant = ParticipantBase & {
  type: "human";
  connection: Connection;
  transfer_notice?: string | null;
};
export type GuardrailQuestion = {
  id?: string;
  question: string;
  required_answer: "yes" | "no";
  probability_threshold?: number;
  response?: string;
};
export type GuardrailEvent = "before_turn" | "after_turn" | "before_outgoing_transfer";
export type Guardrails = Partial<Record<GuardrailEvent, GuardrailQuestion[]>>;
/** A bound range inside an agent prompt, measured in UTF-8 bytes of the prompt string. */
export type ParticipantPromptMention = {
  start: number;
  end: number;
  text: string;
  kind: "participant";
  /** Omitted for legacy display-label bindings; "qualified" requires the exact @participant:ref token. */
  syntax?: "qualified";
  participant_ref: string;
};
export type VariablePromptMention = {
  start: number;
  end: number;
  text: string;
  kind: "variable";
  section: string;
  field: string;
};
/** Portable identity for a bound tool occurrence. tool_ref is the local source alias. */
export type ToolMentionTarget =
  | { type: "participant_transfer" }
  | { type: "call_variable"; tool: string }
  | { type: "host"; tool: string }
  | { type: "platform"; tool: string }
  | { type: "mcp"; integration: string; tool: string };
export type ToolPromptMention = {
  start: number;
  end: number;
  text: string;
  kind: "tool";
  tool_ref: string;
  target: ToolMentionTarget;
};
export type PromptMention = ParticipantPromptMention | VariablePromptMention | ToolPromptMention;
export type AgentParticipant = ParticipantBase & {
  type: "agent";
  model_type?: "llm" | "speech_to_speech";
  prompt: string;
  prompt_mentions?: PromptMention[];
  first_message?: FirstMessage | LegacyFirstMessage;
  tools?: Record<string, ToolSelection>;
  transfers?: string[];
  transfer_history?: TransferHistory | null;
  variable_permissions?: Record<string, VariablePermission>;
  guardrails?: Guardrails;
};
export type EntryParticipant = ParticipantBase & {
  type: "entry";
  opening?: EntryOpening;
  wait_for_key_ms?: number;
  on_no_key?: "hangup" | "handoff";
};
export type EntryOpening =
  | { type: "text"; text: string }
  | { type: "file_url"; url: string }
  | { type: "none" };
export type Participant = HumanParticipant | AgentParticipant;
export type VariableType = "array" | "boolean" | "integer" | "null" | "number" | "object" | "string";
export type VariableSchema = {
  nullable?: boolean;
  type?: VariableType | VariableType[];
  properties?: Record<string, VariableSchema>;
  required?: string[];
  additionalProperties?: boolean;
  enum?: JsonValue[];
  items?: VariableSchema;
  minimum?: number | bigint;
  maximum?: number | bigint;
  exclusiveMinimum?: number | bigint;
  exclusiveMaximum?: number | bigint;
  minItems?: number | bigint;
  maxItems?: number | bigint;
  minLength?: number | bigint;
  maxLength?: number | bigint;
};
export type VariableSection = { schema: VariableSchema };
export type WaitSoundSlot = "call_setup" | "transfer_to_agent" | "transfer_to_human" | "transfer_joining";
export type WaitSounds = Partial<Record<WaitSoundSlot, string | null>> | null;
export type Visibility = "hidden" | "metadata" | "full";

// Optional fields stay omitted until explicitly edited. Parsing never inserts defaults.
export type FlowDefinition = {
  dtmf?: { source: "media_stream" };
  conversation_languages?: string[];
  schema_version: "20261128.01" | "20261125.01" | "20261004.01" | "20260915.01";
  name?: string | null;
  incoming_call?: { caller: string; handled_by: string; phone_handler?: { fallback?: string } };
  outgoing_call?: { callee: string; handled_by: string; ring_timeout_ms?: number };
  entry_caller?: string;
  entry_receiver?: string;
  participants: Record<string, Participant | EntryParticipant> & { __entry__?: EntryParticipant };
  defaults?: { model_type?: "llm" | "speech_to_speech"; capabilities?: Capabilities };
  wait_sounds?: WaitSounds;
  media_policy?: MediaPolicy;
  call_variables?: { sections?: Record<string, VariableSection> };
  transfer_policy?: { attempt_timeout_ms?: number; recovery_destination?: string } | null;
  tool_visibility?: Visibility;
  tool_visibility_overrides?: Record<string, Record<string, Visibility>>;
  limits?: { max_duration_ms?: number };
  /** Highest allocated per-flow `pN` participant ref. Holes are preserved; never reused. */
  participant_key_sequence?: number;
};
export type SourceDocument = { flowDefinition: FlowDefinition; readOnly: boolean; participantKeyFloor?: number; notice?: string };
export type SourceIssue = { code: string; path: string[]; reason: string };
