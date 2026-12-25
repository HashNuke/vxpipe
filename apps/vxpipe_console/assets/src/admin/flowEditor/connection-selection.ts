import { isAsteriskService } from "../sipCredentials";
import type { CallerId, Connection, FlowDefinition } from "./types";

export type ConnectionRole = "incoming" | "outgoing" | "transfer";

export function connectionRole(flowDefinition: FlowDefinition, key: string): ConnectionRole {
  if (flowDefinition.outgoing_call?.callee === key) return "outgoing";
  if ((flowDefinition.incoming_call?.caller ?? flowDefinition.entry_caller) === key) return "incoming";
  return "transfer";
}

export type ConnectionSelection = {
  service: string;
  number?: string;
  loginId?: string;
  callerId?: CallerId;
};

export function selectedConnection(
  role: ConnectionRole,
  previous: Connection,
  { service, number, loginId, callerId }: ConnectionSelection,
): Connection {
  const next: Connection = {
    service,
    mode: role === "incoming" || service === "web" ? "receive" : "dial",
    admission: role === "transfer" ? "transfer" : "start_call",
  };
  if (loginId) next.sip_credential_id = loginId;
  if (service === "web") return next;

  if (role === "outgoing") {
    // An absent number means the create-call request supplies the destination.
    if (previous.number !== undefined) next.number = previous.number;
    return next;
  }

  if (role === "transfer" && previous.mode === "dial" && previous.ring_timeout_ms !== undefined) next.ring_timeout_ms = previous.ring_timeout_ms;
  const wasExtension = isAsteriskService(previous.service);
  if (isAsteriskService(service)) {
    next.connection_type = "sip";
    if (role === "transfer") next.number = wasExtension ? previous.number : "";
  } else if (role === "incoming") {
    next.number = number;
  } else {
    // Preserve a transfer destination across carriers, never across dial plans.
    if (wasExtension || previous.service === "web") next.number = "";
    else if (previous.number_from_variable) next.number_from_variable = previous.number_from_variable;
    else next.number = previous.number;
    if (callerId) next.caller_id = callerId;
  }
  return next;
}
