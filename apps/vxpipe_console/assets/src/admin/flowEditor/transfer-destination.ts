import type { FlowSource } from "./types";

export function isTransferDestination(source: FlowSource, key: string): boolean {
  if (!Object.hasOwn(source.participants, key) || key === "__entry__" || (source.incoming_call?.caller ?? source.outgoing_call?.callee) === key) return false;
  const target = source.participants[key]!;
  if (target.type === "agent") return true;
  if (target.type !== "human") return false;
  const connection = target.connection;
  return connection.service === "web"
    ? connection.mode === "receive" && connection.admission === "transfer"
    : connection.mode === "dial" && (connection.admission === undefined || connection.admission === "transfer");
}
