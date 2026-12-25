import { participant as requireParticipant } from "./edits";
import { isTransferDestination } from "./transfer-destination";
import { keypadRows } from "./keypad-actions";
import { record } from "./validationFields";
import { editSource, requireIdentifier } from "./editSource";
import { canonicalParticipantName, generatedParticipantNumber, nextParticipantKey, occupiedParticipantSequence, uniqueParticipantName } from "./participant-names";
import type { AgentParticipant, FlowDefinition, MediaPolicy, Participant, SourceDocument } from "./types";

export { isTransferDestination };

function requireAuthorKey(key: string) {
  requireIdentifier(key);
  if (key === "__entry__") throw new Error("This key is reserved for Entry.");
}

export function addParticipant(document: SourceDocument, key: string, type: Participant["type"], name?: string): SourceDocument {
  return editSource(document, (flowDefinition) => {
    requireAuthorKey(key);
    if (Object.hasOwn(flowDefinition.participants, key)) throw new Error("That agent key already exists.");
    const participant: Participant = type === "agent"
      ? { type, prompt: "", tools: { hangup: { type: "platform", tool: "hangup" } }, transfers: [] }
      : { type, connection: { service: "web", mode: "receive", admission: "transfer" } };
    const canonical = name === undefined ? undefined : canonicalParticipantName(name);
    if (canonical) participant.name = canonical;
    flowDefinition.participants = { ...flowDefinition.participants, [key]: participant };
    if (generatedParticipantNumber(key) !== undefined) {
      flowDefinition.participant_key_sequence = Math.max(document.participantKeyFloor ?? 0,
        flowDefinition.participant_key_sequence ?? 0, occupiedParticipantSequence(flowDefinition.participants));
    }
  });
}

/** Add a participant with the next numbered ref, a unique default name and a bumped sequence. */
export function addParticipantWithDefaults(document: SourceDocument, type: Participant["type"]): { document: SourceDocument; key: string } {
  const allocated = nextParticipantKey(document.flowDefinition, document.participantKeyFloor);
  const name = uniqueParticipantName(document.flowDefinition, type === "agent" ? "Agent" : "Human");
  return { document: addParticipant(document, allocated.key, type, name), key: allocated.key };
}

/** Rename the display label in place. The source ref and every reference stay untouched. */
export function setParticipantName(document: SourceDocument, key: string, name: string): SourceDocument {
  return editSource(document, (flowDefinition) => {
    requireParticipant(flowDefinition, key);
    const canonical = canonicalParticipantName(name);
    const participant = flowDefinition.participants[key]!;
    if (!canonical) delete participant.name;
    else participant.name = canonical;
  });
}

export function renameParticipant(document: SourceDocument, previous: string, next: string): SourceDocument {
  return editSource(document, (flowDefinition) => {
    requireParticipant(flowDefinition, previous);
    requireAuthorKey(next);
    if (previous === next) return;
    if (Object.hasOwn(flowDefinition.participants, next)) throw new Error("That agent key already exists.");
    flowDefinition.participants = renameKey(flowDefinition.participants, previous, next);
    rewriteReferences(flowDefinition, previous, next);
  });
}

export function removeParticipant(document: SourceDocument, key: string): SourceDocument {
  return editSource(document, (flowDefinition) => {
    requireParticipant(flowDefinition, key);
    if (entryParticipant(flowDefinition) === key) throw new Error("The caller or callee cannot be removed.");
    delete flowDefinition.participants[key];
    rewriteReferences(flowDefinition, key, null);
  });
}

export function setTransfer(document: SourceDocument, from: string, to: string, enabled: boolean): SourceDocument {
  return editSource(document, (flowDefinition) => {
    const participant = requireParticipant(flowDefinition, from);
    if (participant.type !== "agent") throw new Error("Only agents can transfer a call.");
    if (enabled) {
      requireParticipant(flowDefinition, to);
      if (from === to || entryParticipant(flowDefinition) === to) throw new Error("Choose another transfer destination.");
      if (!isTransferDestination(flowDefinition, to)) throw new Error("Choose an agent or a human with transfer admission.");
    }
    const transfers = participant.transfers ?? [];
    participant.transfers = enabled ? [...new Set([...transfers, to])] : transfers.filter((target) => target !== to);
    if (!enabled) rewriteTransferRequirement(participant, to, null);
    cleanTransferVisibility(flowDefinition, from);
  });
}

function entryParticipant(flowDefinition: FlowDefinition): string | undefined {
  return flowDefinition.incoming_call?.caller ?? flowDefinition.outgoing_call?.callee;
}

function renameKey<T>(map: Record<string, T>, previous: string, next: string | null): Record<string, T> {
  return Object.fromEntries(Object.entries(map).flatMap(([key, value]) =>
    key === previous ? (next === null ? [] : [[next, value]]) : [[key, value]],
  ));
}

function references(values: string[], previous: string, next: string | null): string[] {
  return values.flatMap((value) => value === previous ? (next === null ? [] : [next]) : [value]);
}

export function rewriteTransferRequirement(owner: AgentParticipant, previous: string, next: string | null): void {
  const request = owner.tools?.data_request;
  const settings = request?.settings;
  if (request?.type === "platform" && request.tool === "data_request" && Array.isArray(settings?.protected_transfers)) {
    settings.protected_transfers = references(settings.protected_transfers, previous, next);
  }
}

function routes(policy: MediaPolicy | undefined, previous: string, next: string | null): void {
  if (!policy) return;
  for (const field of ["audio_routes", "transcript_routes"] as const) {
    const map = policy[field];
    if (!map) continue;
    policy[field] = Object.fromEntries(Object.entries(renameKey(map, previous, next))
      .map(([key, recipients]) => [key, references(recipients, previous, next)]));
  }
}

function rewriteReferences(flowDefinition: FlowDefinition, previous: string, next: string | null): void {
  if (flowDefinition.incoming_call) {
    if (flowDefinition.incoming_call.caller === previous) flowDefinition.incoming_call.caller = next ?? "";
    if (flowDefinition.incoming_call.handled_by === previous) {
      flowDefinition.incoming_call.handled_by = next ?? "";
      if (!next) delete flowDefinition.incoming_call.phone_handler;
    }
    if (flowDefinition.incoming_call.phone_handler?.fallback === previous) {
      // Keep deletion visible without allowing a reused key to inherit the route.
      flowDefinition.incoming_call.phone_handler.fallback = next ?? "(removed)";
    }
  }
  if (flowDefinition.outgoing_call) {
    if (flowDefinition.outgoing_call.callee === previous) flowDefinition.outgoing_call.callee = next ?? "";
    if (flowDefinition.outgoing_call.handled_by === previous) flowDefinition.outgoing_call.handled_by = next ?? "";
  }
  routes(flowDefinition.media_policy, previous, next);
  if (flowDefinition.tool_visibility_overrides) flowDefinition.tool_visibility_overrides = renameKey(flowDefinition.tool_visibility_overrides, previous, next);
  for (const [key, participant] of Object.entries(flowDefinition.participants)) {
    // Keep removed keys on the action so the inspector can identify and repair the missing reference.
    if (next !== null) {
      for (const { value } of keypadRows(participant.keypad_actions)) {
        if (record(value) && value.type === "transfer" && value.participant === previous) value.participant = next;
      }
    }
    routes(participant.while_present, previous, next);
    if (participant.type !== "agent") continue;
    rewriteTransferRequirement(participant, previous, next);
    if (participant.transfers) {
      participant.transfers = references(participant.transfers, previous, next);
      cleanTransferVisibility(flowDefinition, key);
    }
  }
}

function cleanTransferVisibility(flowDefinition: FlowDefinition, key: string): void {
  const participant = flowDefinition.participants[key];
  const overrides = flowDefinition.tool_visibility_overrides;
  if (participant?.type === "agent" && !participant.transfers?.length && overrides && Object.hasOwn(overrides, key)) {
    delete overrides[key]!.transfer;
  }
}
