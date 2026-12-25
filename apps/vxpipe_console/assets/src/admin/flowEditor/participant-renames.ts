import type { FlowDefinition } from "./types";

export type ParticipantRenames = Record<string, string>;
export type ParticipantRename = {previous: string; next: string};
export type ParticipantKeys = ReadonlyMap<string, string>;

/** Track only participants that existed in this saved (or submitted) snapshot. */
export function snapshotKeys(flowDefinition?: FlowDefinition): ParticipantKeys {
  return new Map(Object.keys(flowDefinition?.participants ?? {}).map(key => [key, key]));
}

export function editedKeys(keys: ParticipantKeys, flowDefinition: FlowDefinition, rename?: ParticipantRename): ParticipantKeys {
  const updated = new Map<string, string>();
  for (const [original, current] of keys) {
    const key = rename?.previous === current ? rename.next : current;
    if (Object.hasOwn(flowDefinition.participants, key)) updated.set(original, key);
  }
  return updated;
}

export function participantRenames(keys: ParticipantKeys): ParticipantRenames | undefined {
  const changed = [...keys].filter(([original, current]) => original !== current);
  return changed.length ? Object.fromEntries(changed) : undefined;
}
