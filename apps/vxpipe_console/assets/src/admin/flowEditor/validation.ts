import type { SourceIssue } from "./types";
import { Fields, record, type ObjectValue } from "./validationFields";
import { validatePolicies } from "./validationPolicies";
import { validateVariables } from "./validationVariables";
import { occupiedParticipantSequence, validateParticipantNames } from "./participant-names";
import { validateParticipant } from "./validationParticipants";

import { conversationLanguageCodes } from "./conversation-language-codes";

export const currentSchemaVersion = "20261128.01";

const rootFields = ["dtmf", "conversation_languages", "schema_version", "name", "incoming_call", "outgoing_call", "participants", "defaults", "wait_sounds", "media_policy", "call_variables", "transfer_policy", "tool_visibility", "tool_visibility_overrides", "limits", "participant_key_sequence"];

export function validateSource(value: unknown): SourceIssue[] {
  const fields = new Fields();
  const flowDefinition = fields.object(value, [], rootFields);
  fields.enumeration(flowDefinition.schema_version, ["schema_version"], [currentSchemaVersion]);
  if (flowDefinition.dtmf !== undefined) {
    const dtmf = fields.object(flowDefinition.dtmf, ["dtmf"], ["source"]);
    fields.enumeration(dtmf.source, ["dtmf", "source"], ["media_stream"]);
  }
  const languages = flowDefinition.conversation_languages;
  if (languages !== undefined && (!Array.isArray(languages) || languages.some(code => !conversationLanguageCodes.includes(code)) || new Set(languages).size !== languages.length)) {
    fields.issue(["conversation_languages"], "must list distinct supported language tags");
  }
  fields.text(flowDefinition.name, ["name"], 256, true);
  const allParticipants = fields.object(flowDefinition.participants, ["participants"]);
  const { __entry__: entry, ...participants } = allParticipants;
  if (Object.hasOwn(allParticipants, "__entry__")) validateParticipant(fields, flowDefinition, "__entry__", entry, participants);
  if (flowDefinition.participant_key_sequence !== undefined) {
    const path = ["participant_key_sequence"];
    if (typeof flowDefinition.schema_version === "string" && flowDefinition.schema_version === currentSchemaVersion) {
      fields.integer(flowDefinition.participant_key_sequence, path, occupiedParticipantSequence(participants), Number.MAX_SAFE_INTEGER);
    } else {
      fields.issue(path, "is not supported in this schema version");
    }
  }
  if (!Object.keys(allParticipants).length) fields.issue(["participants"], "must be a non-empty object");
  for (const [key, participant] of Object.entries(participants)) validateParticipant(fields, flowDefinition, key, participant, participants);
  validateParticipantNames(fields, participants);
  direction(fields, flowDefinition, participants);
  validatePolicies(fields, flowDefinition, participants);
  validateVariables(fields, flowDefinition, participants);
  if (flowDefinition.transfer_policy !== undefined && flowDefinition.transfer_policy !== null) {
    const policy = fields.object(flowDefinition.transfer_policy, ["transfer_policy"], ["attempt_timeout_ms", "recovery_destination"]);
    if (Object.hasOwn(policy, "recovery_destination")) validateRecoveryDestination(fields, flowDefinition, participants, policy.recovery_destination);
    if (Object.hasOwn(policy, "attempt_timeout_ms")) fields.integer(policy.attempt_timeout_ms, ["transfer_policy", "attempt_timeout_ms"], 1000, 120000, "must be between 1 and 120 seconds");
  }
  if (flowDefinition.limits !== undefined) {
    const limits = fields.object(flowDefinition.limits, ["limits"], ["max_duration_ms"]);
    if (Object.hasOwn(limits, "max_duration_ms")) fields.integer(limits.max_duration_ms, ["limits", "max_duration_ms"], 1000, 86400000, "must be between 1 and 86400 seconds");
  }
  return fields.issues;
}

function validateRecoveryDestination(fields: Fields, flowDefinition: ObjectValue, participants: ObjectValue, key: unknown): void {
  const path = ["transfer_policy", "recovery_destination"];
  if (!fields.identifier(key, path)) return;
  const incoming = record(flowDefinition.incoming_call) ? flowDefinition.incoming_call : {};
  const callerKey = incoming.caller;
  const handlerKey = incoming.handled_by;
  const caller = typeof callerKey === "string" ? participants[callerKey] : undefined;
  const handler = typeof handlerKey === "string" ? participants[handlerKey] : undefined;
  const target = participants[key];
  if (record(caller) && record(caller.connection) && record(handler) && handler.type === "agent" &&
      Array.isArray(handler.transfers) && handler.transfers.includes(key) && record(target) &&
      target.type === "human" && record(target.connection) && target.connection.mode === "dial" &&
      target.connection.service !== "web" && target.connection.service === caller.connection.service &&
      typeof target.connection.number === "string" && target.connection.number !== caller.connection.number) return;
  fields.issue(path, "must reference a permitted human agent with a distinct fixed number on the inbound telephone service");
}

export function canReceiveEntry(connection: unknown): boolean {
  return record(connection) && connection.mode === "receive" && connection.admission === "start_call";
}

export const transferOnlyMessage = "This person can only receive transfers. Choose another handler.";

function direction(fields: Fields, flowDefinition: ObjectValue, participants: ObjectValue): void {
  const outgoing = Object.hasOwn(flowDefinition, "outgoing_call");
  const incoming = Object.hasOwn(flowDefinition, "incoming_call");
  if (outgoing === incoming) { fields.issue([], "must declare exactly one of incoming_call or outgoing_call"); return; }
  for (const key of ["entry_caller", "entry_receiver"]) {
    if (Object.hasOwn(flowDefinition, key)) fields.issue([key], "is not supported in this schema version");
  }
  const block = outgoing ? "outgoing_call" : "incoming_call";
  const callerField = outgoing ? "callee" : "caller";
  const flow = fields.object(flowDefinition[block], [block], outgoing ? ["callee", "handled_by", "ring_timeout_ms"] : ["caller", "handled_by", "phone_handler"]);
  const entry = flow[callerField];
  const handler = flow["handled_by"];
  const entryPath = [block, callerField];
  const handlerPath = [block, "handled_by"];
  for (const [key, path] of [[entry, entryPath], [handler, handlerPath]] as const) {
    if (path === handlerPath && (key === "" || key === undefined)) {
      fields.issue(path, "Choose who will answer this call.");
    } else if (fields.identifier(key, path) && !Object.hasOwn(participants, key)) {
      fields.issue(path, path === handlerPath ? "Choose who will answer this call." : "must reference a caller, callee or agent");
    }
  }
  if (entry === handler) fields.issue(handlerPath, "must differ from the caller or callee");
  const caller = typeof entry === "string" && Object.hasOwn(participants, entry) ? participants[entry] : undefined;
  const receiver = typeof handler === "string" && Object.hasOwn(participants, handler) ? participants[handler] : undefined;
  if (typeof entry === "string" && record(caller)) {
    for (const field of ["capabilities", "while_present"]) if (Object.hasOwn(caller, field)) fields.issue(["participants", entry, field], "Entry uses the call defaults");
  }
  if (record(caller) && caller.type !== "human") fields.issue(entryPath, "must reference a human caller or callee");
  if (incoming && Object.hasOwn(flow,"phone_handler")) {
    const path = [block,"phone_handler"];
    const route = fields.object(flow.phone_handler,path,["fallback"]);
    const primary = staffPhone(receiver);
    const inbound = record(caller) && record(caller.connection) ? caller.connection.number : undefined;
    if (!primary || primary === inbound) fields.issue(path,"Choose a staff phone with a distinct fixed number.");
    if (Object.hasOwn(route,"fallback")) {
      const key = route.fallback;
      const backup = typeof key === "string" && Object.hasOwn(participants, key) ? participants[key] : undefined;
      const number = staffPhone(backup);
      if (!(record(backup) && backup.type === "agent") && (!number || number === inbound || number === primary))
        fields.issue([...path,"fallback"],"This destination is unavailable. Choose another backup or end the call.");
    }
  } else if (incoming && record(receiver) && receiver.type === "human" && !canReceiveEntry(receiver.connection)) {
    fields.issue(handlerPath, staffPhone(receiver) ? unmarkedPhone : transferOnlyMessage);
  }
  if (outgoing && record(receiver) && receiver.type !== "agent") fields.issue(handlerPath, "must reference an AI agent");
  if (record(caller) && record(caller.connection)) {
    const connection = caller.connection;
    const valid = outgoing
      ? connection.service !== "web" && connection.mode === "dial" && (connection.admission === undefined || connection.admission === "start_call")
      : canReceiveEntry(connection);
    if (!valid) fields.issue(entryPath, "must have the direction's initial connection intent");
  }
  if (outgoing && Object.hasOwn(flow, "ring_timeout_ms")) fields.integer(flow.ring_timeout_ms, [block, "ring_timeout_ms"], 5000, 60000, "must be between 5 and 60 seconds");
}

export const unmarkedPhone = "Select this phone again to enable dialing on answer.";

export function staffPhone(value: unknown): string | undefined {
  if (!record(value) || value.type !== "human" || !record(value.connection)) return;
  const c = value.connection;
  if (c.mode === "dial" && typeof c.service === "string" && c.service && c.service !== "web" &&
      (c.admission === undefined || c.admission === "transfer") && !c.number_from_variable &&
      typeof c.number === "string" && c.number) return c.number;
}
