import { record } from "./validationFields";
import type { FlowSource } from "./types";

export function ensureEntry(source: FlowSource) {
  source.schema_version = "20261128.01";
  return source.participants.__entry__ ??= { type: "entry" };
}

export function pruneEntry(source: FlowSource) {
  const entry = source.participants.__entry__;
  if (!entry) return;
  const groups = entry.keypad_actions;
  if (record(groups) && Object.entries(groups).every(([presser, group]) =>
    presser === "caller" && record(group) && Object.keys(group).length === 0)) {
    delete entry.keypad_actions;
  }
  if (Object.keys(entry).every(key => key === "type")) delete source.participants.__entry__;
}
