import { Fields, record, type ObjectValue } from "./validationFields";

const numberedKey = /^p([1-9]\d*)$/;

export function occupiedParticipantSequence(participants: Record<string, unknown>): number {
  let highest = 0;
  for (const key of Object.keys(participants)) {
    const match = numberedKey.exec(key);
    if (match && Number.isSafeInteger(Number(match[1]))) highest = Math.max(highest, Number(match[1]));
  }
  return highest;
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
