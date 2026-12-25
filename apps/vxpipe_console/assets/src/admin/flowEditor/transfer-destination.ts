import type { FlowDefinition } from "./types";

export function isTransferDestination(flowDefinition: FlowDefinition, key: string): boolean {
  if (!Object.hasOwn(flowDefinition.participants, key) || key === "__entry__" || (flowDefinition.incoming_call?.caller ?? flowDefinition.outgoing_call?.callee) === key) return false;
  const target = flowDefinition.participants[key]!;
  if (target.type === "agent") return true;
  if (target.type !== "human") return false;
  const connection = target.connection;
  return connection.service === "web"
    ? connection.mode === "receive" && connection.admission === "transfer"
    : connection.mode === "dial" && (connection.admission === undefined || connection.admission === "transfer");
}
