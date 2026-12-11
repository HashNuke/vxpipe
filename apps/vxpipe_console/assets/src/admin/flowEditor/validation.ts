import type { SourceIssue } from "./types";
import { Fields, record, type ObjectValue } from "./validationFields";
import { validatePolicies } from "./validationPolicies";
import { validateVariables } from "./validationVariables";
import { editableSchemaVersions } from "./editSource";
import { occupiedParticipantSequence, validateParticipantNames } from "./participant-names";
import { validateParticipant } from "./validationParticipants";

import { conversationLanguageCodes } from "./conversation-language-codes";

const rootFields = ["dtmf", "conversation_languages", "schema_version", "name", "incoming_call", "outgoing_call", "entry_caller", "entry_receiver", "participants", "defaults", "opening_audio", "wait_sounds", "media_policy", "call_variables", "transfer_policy", "tool_visibility", "tool_visibility_overrides", "limits", "participant_key_sequence"];

export function validateSource(value: unknown): SourceIssue[] {
  const fields = new Fields();
  const source = fields.object(value, [], rootFields);
  fields.enumeration(source.schema_version, ["schema_version"], ["20261128.01", "20261125.01", "20261004.01", "20260915.01"]);
  if (source.dtmf !== undefined) {
    const dtmf = fields.object(source.dtmf, ["dtmf"], ["source"]);
    fields.enumeration(dtmf.source, ["dtmf", "source"], ["media_stream"]);
  }
  const languages = source.conversation_languages;
  if (languages !== undefined && (!Array.isArray(languages) || languages.some(code => !conversationLanguageCodes.includes(code)) || new Set(languages).size !== languages.length)) {
    fields.issue(["conversation_languages"], "must list distinct supported language tags");
  }
  fields.text(source.name, ["name"], 256, true);
  const allParticipants = fields.object(source.participants, ["participants"]);
  const { __entry__: entry, ...participants } = allParticipants;
  if (Object.hasOwn(allParticipants, "__entry__")) validateParticipant(fields, source, "__entry__", entry, participants);
  if (source.participant_key_sequence !== undefined) {
    const path = ["participant_key_sequence"];
    if (typeof source.schema_version === "string" && editableSchemaVersions.includes(source.schema_version)) {
      fields.integer(source.participant_key_sequence, path, occupiedParticipantSequence(participants), Number.MAX_SAFE_INTEGER);
    } else {
      fields.issue(path, "is not supported in this schema version");
    }
  }
  if (!Object.keys(allParticipants).length) fields.issue(["participants"], "must be a non-empty object");
  for (const [key, participant] of Object.entries(participants)) validateParticipant(fields, source, key, participant, participants);
  validateParticipantNames(fields, participants);
  direction(fields, source, participants);
  validatePolicies(fields, source, participants);
  validateVariables(fields, source, participants);
  if (source.transfer_policy !== undefined && source.transfer_policy !== null) {
    const policy = fields.object(source.transfer_policy, ["transfer_policy"], ["attempt_timeout_ms", "recovery_destination"]);
    if (Object.hasOwn(policy, "recovery_destination")) validateRecoveryDestination(fields, source, participants, policy.recovery_destination);
    if (Object.hasOwn(policy, "attempt_timeout_ms")) fields.integer(policy.attempt_timeout_ms, ["transfer_policy", "attempt_timeout_ms"], 1000, 120000, "must be between 1 and 120 seconds");
  }
  if (source.limits !== undefined) {
    const limits = fields.object(source.limits, ["limits"], ["max_duration_ms"]);
    if (Object.hasOwn(limits, "max_duration_ms")) fields.integer(limits.max_duration_ms, ["limits", "max_duration_ms"], 1000, 86400000, "must be between 1 and 86400 seconds");
  }
  return fields.issues;
}

function validateRecoveryDestination(fields: Fields, source: ObjectValue, participants: ObjectValue, key: unknown): void {
  const path = ["transfer_policy", "recovery_destination"];
  if (!fields.identifier(key, path)) return;
  const incoming = record(source.incoming_call) ? source.incoming_call : {};
  const callerKey = incoming.caller ?? source.entry_caller;
  const handlerKey = incoming.handled_by ?? source.entry_receiver;
  const caller = typeof callerKey === "string" ? participants[callerKey] : undefined;
  const handler = typeof handlerKey === "string" ? participants[handlerKey] : undefined;
  const target = participants[key];
  if (record(caller) && record(caller.connection) && record(handler) && handler.type === "agent" &&
      Array.isArray(handler.transfers) && handler.transfers.includes(key) && record(target) &&
      target.type === "human" && record(target.connection) && target.connection.mode === "dial" &&
      target.connection.service !== "web" && target.connection.service === caller.connection.service &&
      typeof target.connection.number === "string" && target.connection.number !== caller.connection.number) return;
  fields.issue(path, "must reference a permitted human transfer participant with a distinct fixed number on the inbound telephone service");
}

function direction(fields: Fields, source: ObjectValue, participants: ObjectValue): void {
  const legacy = source.schema_version === "20260915.01";
  const outgoing = Object.hasOwn(source, "outgoing_call");
  const incoming = Object.hasOwn(source, "incoming_call");
  if (!legacy && outgoing === incoming) { fields.issue([], "must declare exactly one of incoming_call or outgoing_call"); return; }
  for (const key of legacy ? ["incoming_call", "outgoing_call"] : ["entry_caller", "entry_receiver"]) {
    if (Object.hasOwn(source, key)) fields.issue([key], "is not supported in this schema version");
  }
  const block = outgoing ? "outgoing_call" : "incoming_call";
  const callerField = outgoing ? "callee" : "caller";
  const flow = legacy ? source : fields.object(source[block], [block], outgoing ? ["callee", "handled_by", "ring_timeout_ms"] : ["caller", "handled_by"]);
  const entry = flow[legacy ? "entry_caller" : callerField];
  const handler = flow[legacy ? "entry_receiver" : "handled_by"];
  const entryPath = legacy ? ["entry_caller"] : [block, callerField];
  const handlerPath = legacy ? ["entry_receiver"] : [block, "handled_by"];
  for (const [key, path] of [[entry, entryPath], [handler, handlerPath]] as const) {
    if (fields.identifier(key, path) && !Object.hasOwn(participants, key)) fields.issue(path, "must reference a participant");
  }
  if (entry === handler) fields.issue(handlerPath, "must differ from the caller or callee");
  const caller = typeof entry === "string" && Object.hasOwn(participants, entry) ? participants[entry] : undefined;
  const receiver = typeof handler === "string" && Object.hasOwn(participants, handler) ? participants[handler] : undefined;
  if ((source.schema_version === "20261128.01" || source.schema_version === "20261125.01") && typeof entry === "string" && record(caller)) {
    for (const field of ["capabilities", "while_present"]) if (Object.hasOwn(caller, field)) fields.issue(["participants", entry, field], "Entry uses the call defaults");
  }
  if (record(caller) && caller.type !== "human") fields.issue(entryPath, "must reference a human participant");
  if (outgoing && record(receiver) && receiver.type !== "agent") fields.issue(handlerPath, "must reference an agent participant");
  if (!legacy && record(caller) && record(caller.connection)) {
    const connection = caller.connection;
    const valid = outgoing
      ? connection.service !== "web" && connection.mode === "dial" && (connection.admission === undefined || connection.admission === "start_call")
      : connection.mode === "receive" && connection.admission === "start_call";
    if (!valid) fields.issue(entryPath, "must have the direction's initial connection intent");
  }
  if (outgoing && Object.hasOwn(flow, "ring_timeout_ms")) fields.integer(flow.ring_timeout_ms, [block, "ring_timeout_ms"], 5000, 60000, "must be between 5 and 60 seconds");
}
