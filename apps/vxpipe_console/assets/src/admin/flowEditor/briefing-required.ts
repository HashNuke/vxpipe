import { keypadRows } from "./keypad-actions";
import { isTransferDestination } from "./transfer-destination";
import type { FlowDefinition } from "./types";
import { record } from "./validationFields";

// Keep eligibility separate from how this call actually reaches the phone.
// A declared screened route still needs its briefing even if disconnected.
export function needsBriefing(flowDefinition: FlowDefinition, key: string): boolean {
  if (!isTransferDestination(flowDefinition, key)) return false;
  const entry = flowDefinition.incoming_call;
  if (!entry?.phone_handler || (key !== entry.handled_by && key !== entry.phone_handler.fallback)) return true;
  if (flowDefinition.transfer_policy?.recovery_destination === key) return true;
  return Object.values(flowDefinition.participants).some(owner =>
    (owner?.type === "agent" && Array.isArray(owner.transfers) && owner.transfers.includes(key)) ||
    keypadRows(owner?.keypad_actions).some(({ value }) => record(value) && value.type === "transfer" && value.participant === key));
}
