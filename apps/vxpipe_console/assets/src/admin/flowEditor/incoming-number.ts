import type { InspectorProps } from "./inspectorTypes";

export function incomingNumberFor(service: string, source: InspectorProps["document"]["source"]): string | undefined {
  const callerKey = source.incoming_call?.caller;
  if (!callerKey) return undefined;
  const caller = source.participants[callerKey];
  if (!caller || caller.type !== "human") return undefined;
  const connection = caller.connection;
  if (connection.service !== service || connection.service === "web" || connection.mode !== "receive") return undefined;
  if (connection.admission !== undefined && connection.admission !== "start_call") return undefined;
  return typeof connection.number === "string" && /^\+[1-9][0-9]{1,14}$/.test(connection.number) ? connection.number : undefined;
}
