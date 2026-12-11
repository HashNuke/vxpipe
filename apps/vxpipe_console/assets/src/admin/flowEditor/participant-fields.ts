import type { ObjectValue } from "./validationFields";

const agentFields = ["model_type", "prompt", "prompt_mentions", "first_message", "tools", "transfers", "transfer_history", "variable_permissions", "guardrails"];
const humanFields = ["connection", "transfer_notice"];

export function participantTypeFields(type: unknown): readonly string[] {
  return type === "agent" ? agentFields : humanFields;
}

export function keypadPressers(kind: unknown): readonly ("caller" | "self")[] {
  return kind === "human" ? ["caller", "self"] : ["caller"];
}

/** An omitted list on a participant that supports transfers grants no destinations. */
export function transferAllowlist(owner: ObjectValue): readonly unknown[] | undefined {
  if (!participantTypeFields(owner.type).includes("transfers")) return undefined;
  return Array.isArray(owner.transfers) ? owner.transfers : [];
}
