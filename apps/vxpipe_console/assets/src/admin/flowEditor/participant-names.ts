import { Fields, record, type ObjectValue } from "./validationFields";
import type { FlowDefinition, SourceDocument } from "./types";

/** The label an author sees for a participant: its explicit name, else its ref. */
export function effectiveParticipantName(flowDefinition: FlowDefinition, key: string): string {
  const participant = Object.hasOwn(flowDefinition.participants, key) ? flowDefinition.participants[key] : undefined;
  if (participant && typeof participant.name === "string" && participant.name) return participant.name;
  return key;
}

/** Canonical editor input: trimmed NFC spelling used for display and comparison. */
export function canonicalParticipantName(input: string): string {
  return input.trim().normalize("NFC");
}

export function generatedParticipantNumber(key: string): number | undefined {
  if (!/^p[1-9]\d{0,15}$/.test(key)) return undefined;
  const number = Number(key.slice(1));
  return Number.isSafeInteger(number) ? number : undefined;
}

export function occupiedParticipantSequence(participants: Record<string, unknown>): number {
  let highest = 0;
  for (const key of Object.keys(participants)) highest = Math.max(highest, generatedParticipantNumber(key) ?? 0);
  return highest;
}

/** Carry identity history outside the portable source, including across raw JSON edits. */
export function retainParticipantFloor(document: SourceDocument, previousFloor = 0): SourceDocument {
  const watermark = document.flowDefinition.participant_key_sequence;
  const floor = Math.max(previousFloor, document.participantKeyFloor ?? 0, occupiedParticipantSequence(document.flowDefinition.participants),
    typeof watermark === "number" && Number.isSafeInteger(watermark) ? watermark : 0);
  return floor > 0 ? { ...document, participantKeyFloor: floor } : document;
}

/** Allocate the next per-flow `pN` ref without reusing retired numbers. */
export function nextParticipantKey(flowDefinition: FlowDefinition, floor = 0): { key: string; sequence: number } {
  const stored = flowDefinition.participant_key_sequence ?? 0;
  const next = Math.max(floor, stored, occupiedParticipantSequence(flowDefinition.participants)) + 1;
  if (!Number.isSafeInteger(next) || next < 1) throw new Error("The flow has used every available agent reference.");
  return { key: `p${next}`, sequence: next };
}

/** Choose `Base`, `Base 2`, … avoiding every effective name in the flow. */
export function uniqueParticipantName(flowDefinition: FlowDefinition, base: string): string {
  const taken = new Set(Object.keys(flowDefinition.participants).filter(key => key !== "__entry__").map((key) => canonicalParticipantName(effectiveParticipantName(flowDefinition, key))));
  const root = canonicalParticipantName(base) || "Participant";
  if (!taken.has(root)) return root;
  for (let index = 2; ; index++) {
    const candidate = `${root} ${index}`;
    if (!taken.has(candidate)) return candidate;
  }
}

export function validateParticipantNames(fields: Fields, participants: ObjectValue) {
  const groups = new Map<string, string[]>();
  for (const [key, participant] of Object.entries(participants)) {
    if (!record(participant)) continue;
    const name = Object.hasOwn(participant, "name") ? participant.name : key;
    if (typeof name !== "string" || !name || name !== name.trim() || name !== name.normalize("NFC") ||
        /[\p{Cc}\p{Zl}\p{Zp}\p{Cs}]/u.test(name) || new TextEncoder().encode(name).length > 128) {
      fields.issue(["participants", key, "name"], "must be a trimmed, single-line NFC name of at most 128 bytes");
      continue;
    }
    const keys = groups.get(name) ?? [];
    keys.push(key);
    groups.set(name, keys);
  }
  const conflicts: string[] = [];
  for (const keys of groups.values()) {
    if (keys.length < 2) continue;
    for (const key of keys) {
      const participant = participants[key];
      if (record(participant) && Object.hasOwn(participant, "name")) {
        conflicts.push(key);
      }
    }
  }
  for (const key of conflicts.sort()) fields.issue(["participants", key, "name"], "must be unique within the flow");
}
