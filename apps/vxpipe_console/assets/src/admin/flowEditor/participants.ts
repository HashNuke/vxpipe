import { participant as requireParticipant } from "./edits";
import { isTransferDestination } from "./transfer-destination";
import { keypadRows } from "./keypad-actions";
import { record } from "./validationFields";
import { editSource, requireIdentifier } from "./editSource";
import { canonicalParticipantName, generatedParticipantNumber, nextParticipantKey, occupiedParticipantSequence, uniqueParticipantName } from "./participant-names";
import type { AgentParticipant, FlowSource, MediaPolicy, Participant, SourceDocument } from "./types";

export { isTransferDestination };

function requireAuthorKey(key: string) {
  requireIdentifier(key);
  if (key === "__entry__") throw new Error("This key is reserved for Entry.");
}

export function addParticipant(document: SourceDocument, key: string, type: Participant["type"], name?: string): SourceDocument {
  return editSource(document, (source) => {
    requireAuthorKey(key);
    if (Object.hasOwn(source.participants, key)) throw new Error("That agent key already exists.");
    const participant: Participant = type === "agent"
      ? { type, prompt: "", tools: { hangup: { type: "platform", tool: "hangup" } }, transfers: [] }
      : { type, connection: { service: "web", mode: "receive", admission: "transfer" } };
    const canonical = name === undefined ? undefined : canonicalParticipantName(name);
    if (canonical) participant.name = canonical;
    source.participants = { ...source.participants, [key]: participant };
    if (generatedParticipantNumber(key) !== undefined) {
      source.participant_key_sequence = Math.max(document.participantKeyFloor ?? 0,
        source.participant_key_sequence ?? 0, occupiedParticipantSequence(source.participants));
    }
  });
}

/** Add a participant with the next numbered ref, a unique default name and a bumped sequence. */
export function addParticipantWithDefaults(document: SourceDocument, type: Participant["type"]): { document: SourceDocument; key: string } {
  const allocated = nextParticipantKey(document.source, document.participantKeyFloor);
  const name = uniqueParticipantName(document.source, type === "agent" ? "Agent" : "Human");
  return { document: addParticipant(document, allocated.key, type, name), key: allocated.key };
}

/** Rename the display label in place. The source ref and every reference stay untouched. */
export function setParticipantName(document: SourceDocument, key: string, name: string): SourceDocument {
  return editSource(document, (source) => {
    requireParticipant(source, key);
    const canonical = canonicalParticipantName(name);
    const participant = source.participants[key]!;
    if (!canonical) delete participant.name;
    else participant.name = canonical;
  });
}

export function renameParticipant(document: SourceDocument, previous: string, next: string): SourceDocument {
  return editSource(document, (source) => {
    requireParticipant(source, previous);
    requireAuthorKey(next);
    if (previous === next) return;
    if (Object.hasOwn(source.participants, next)) throw new Error("That agent key already exists.");
    source.participants = renameKey(source.participants, previous, next);
    rewriteReferences(source, previous, next);
  });
}

export function removeParticipant(document: SourceDocument, key: string): SourceDocument {
  return editSource(document, (source) => {
    requireParticipant(source, key);
    if (entryParticipant(source) === key) throw new Error("The caller or callee cannot be removed.");
    delete source.participants[key];
    rewriteReferences(source, key, null);
  });
}

export function setTransfer(document: SourceDocument, from: string, to: string, enabled: boolean): SourceDocument {
  return editSource(document, (source) => {
    const participant = requireParticipant(source, from);
    if (participant.type !== "agent") throw new Error("Only agents can transfer a call.");
    if (enabled) {
      requireParticipant(source, to);
      if (from === to || entryParticipant(source) === to) throw new Error("Choose another transfer destination.");
      if (!isTransferDestination(source, to)) throw new Error("Choose an agent or a human with transfer admission.");
    }
    const transfers = participant.transfers ?? [];
    participant.transfers = enabled ? [...new Set([...transfers, to])] : transfers.filter((target) => target !== to);
    if (!enabled) rewriteTransferRequirement(participant, to, null);
    cleanTransferVisibility(source, from);
  });
}

function entryParticipant(source: FlowSource): string | undefined {
  return source.incoming_call?.caller ?? source.outgoing_call?.callee;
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

function rewriteReferences(source: FlowSource, previous: string, next: string | null): void {
  if (source.incoming_call) {
    if (source.incoming_call.caller === previous) source.incoming_call.caller = next ?? "";
    if (source.incoming_call.handled_by === previous) {
      source.incoming_call.handled_by = next ?? "";
      if (!next) delete source.incoming_call.phone_handler;
    }
    if (source.incoming_call.phone_handler?.fallback === previous) {
      // Keep deletion visible without allowing a reused key to inherit the route.
      source.incoming_call.phone_handler.fallback = next ?? "(removed)";
    }
  }
  if (source.outgoing_call) {
    if (source.outgoing_call.callee === previous) source.outgoing_call.callee = next ?? "";
    if (source.outgoing_call.handled_by === previous) source.outgoing_call.handled_by = next ?? "";
  }
  routes(source.media_policy, previous, next);
  if (source.tool_visibility_overrides) source.tool_visibility_overrides = renameKey(source.tool_visibility_overrides, previous, next);
  for (const [key, participant] of Object.entries(source.participants)) {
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
      cleanTransferVisibility(source, key);
    }
  }
}

function cleanTransferVisibility(source: FlowSource, key: string): void {
  const participant = source.participants[key];
  const overrides = source.tool_visibility_overrides;
  if (participant?.type === "agent" && !participant.transfers?.length && overrides && Object.hasOwn(overrides, key)) {
    delete overrides[key]!.transfer;
  }
}
