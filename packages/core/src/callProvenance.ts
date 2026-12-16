import type { ActivityEvent, JsonValue, VariableSection, VariableUpdate } from "./types.js";

function invalid(): never {
  throw new TypeError("Invalid call provenance");
}

function record(value: unknown): Record<string, unknown> {
  if (value === null || typeof value !== "object" || Array.isArray(value)) invalid();
  return value as Record<string, unknown>;
}

function text(value: unknown): string {
  return typeof value === "string" ? value : invalid();
}

function triggerSource(value: unknown) {
  return value === "model" || value === "dtmf" ? value : invalid();
}

function keypadIdentity(item: Record<string, unknown>) {
  return { key: text(item.key), pressedBy: text(item.pressed_by), eventId: text(item.event_id) };
}

export function parseTransferTrigger(value: unknown): NonNullable<ActivityEvent["trigger"]> {
  const item = record(value);
  if (item.type === "entry" && (item.reason === "opening_completed" || item.reason === "key_wait_elapsed"))
    return { type: item.type, reason: item.reason };
  const type = triggerSource(item.type);
  if (type === "dtmf") return { type, ...keypadIdentity(item) };
  return { type, toolCallId: text(item.tool_call_id), ...(item.conversation_item_id !== undefined && {
    conversationItemId: item.conversation_item_id === null ? null : text(item.conversation_item_id),
  }) };
}

export function parseKeypadPress(value: unknown): NonNullable<ActivityEvent["keypad"]> {
  const item = record(value);
  const identity = { ...keypadIdentity(item), ...(item.owner_name !== undefined && { ownerName: text(item.owner_name) }) };
  const { status, reason, action } = record(item.outcome);
  if (status === "ignored" && (reason === "opening_playing" || reason === "no_matching_action" || reason === "no_active_participant" || reason === "transfer_in_progress"))
    return { ...identity, outcome: { status, reason } };
  if (status === "applied") return { ...identity, outcome: { status, action: text(action) } };
  if (status === "failed") return { ...identity, outcome: { status, action: text(action), reason: text(reason) } };
  return invalid();
}

export function parseVariableProperties(value: unknown): NonNullable<VariableSection["properties"]> {
  if (!Array.isArray(value)) invalid();
  return value.map(entry => {
    const item = record(entry);
    if (!Array.isArray(item.path) || !item.path.length) invalid();
    const path = item.path.map(text);
    if (item.last_setter === null) return { path, lastSetter: null };
    const setter = record(item.last_setter);
    return { path, lastSetter: { source: variableSource(setter.source), eventId: text(setter.event_id),
      conversationItemId: setter.conversation_item_id === null ? null : text(setter.conversation_item_id) } };
  });
}

function variableSource(value: unknown) {
  return value === "api" || value === "data_request" ? value : triggerSource(value);
}

function json(value: unknown): JsonValue {
  if (value === null || typeof value === "string" || typeof value === "boolean" ||
      (typeof value === "number" && Number.isFinite(value))) return value;
  if (Array.isArray(value)) return value.map(json);
  return Object.fromEntries(Object.entries(record(value)).map(([key, child]) => [key, json(child)]));
}

function change(value: unknown) {
  const item = record(value);
  if (!Array.isArray(item.path) || item.path.length === 0) invalid();
  return { path: item.path.map(text), value: json(item.value) };
}

export function parseVariableUpdate(value: unknown): VariableUpdate {
  const item = record(value);
  const eventId = text(item.event_id);
  const globalRevision = item.global_revision;
  const entries = Object.entries(record(item.changes));
  if (!eventId || typeof globalRevision !== "number" || !Number.isSafeInteger(globalRevision) ||
      globalRevision < 1 || !entries.length) invalid();
  const changes = Object.fromEntries(entries.map(([name, fields]) => {
    if (!Array.isArray(fields)) invalid();
    return [name, fields.map(change)];
  }));
  const common = { eventId, globalRevision, changes };
  if (item.source === "api") {
    if (item.request_id !== undefined || item.success !== undefined || item.decision_cleared !== undefined) invalid();
    return { ...common, source: "api" };
  }
  const requestId = text(item.request_id);
  if (item.source !== "data_request" || !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(requestId)) invalid();
  const success = item.success;
  if (success !== undefined && typeof success !== "boolean") invalid();
  if (item.decision_cleared !== undefined && (item.decision_cleared !== true || success !== undefined)) invalid();
  return { ...common, source: "data_request", requestId,
    ...(success !== undefined && { success }),
    ...(item.decision_cleared === true && { decisionCleared: true as const }) };
}
