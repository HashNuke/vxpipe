import { record } from "./validationFields";
import type { FlowDefinition } from "./types";

export function ensureEntry(flowDefinition: FlowDefinition) {
  flowDefinition.schema_version = "20261128.01";
  return flowDefinition.participants.__entry__ ??= { type: "entry" };
}

export function pruneEntry(flowDefinition: FlowDefinition) {
  const entry = flowDefinition.participants.__entry__;
  if (!entry) return;
  const groups = entry.keypad_actions;
  if (record(groups) && Object.entries(groups).every(([presser, group]) =>
    presser === "caller" && record(group) && Object.keys(group).length === 0)) {
    delete entry.keypad_actions;
  }
  if (Object.keys(entry).every(key => key === "type")) delete flowDefinition.participants.__entry__;
}
