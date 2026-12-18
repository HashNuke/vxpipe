import { useState } from "react";
import type { ConnectedClient } from "./authenticationApi";
import type { ConnectedClientsViewProps } from "./ConnectedClientsView";

export type ConnectionsScenario = "connected" | "empty" | "loading" | "unavailable" | "revoke-failure" | "revoking";

const clients: ConnectedClient[] = [
  { public_id: "example-codex", client_name: "Codex", resource: "https://voice.example.test/mcp", inserted_at: "2026-11-11T12:00:00Z", expires_at: "2026-12-11T12:00:00Z" },
  { public_id: "example-research", client_name: "Research assistant", resource: "https://voice.example.test/mcp", inserted_at: "2026-11-06T12:00:00Z", expires_at: "2026-12-06T12:00:00Z" },
];

export function useConnectedClientsFixture(scenario: ConnectionsScenario = "connected"): ConnectedClientsViewProps {
  const [connections, setConnections] = useState(scenario === "empty" ? [] : clients);
  const [failed, setFailed] = useState(scenario === "unavailable");
  const error = "The request could not be completed. Try again.";
  return {
    connections: failed || scenario === "loading" ? undefined : connections,
    loadError: failed ? error : undefined,
    onRetry: () => setFailed(false),
    onRevoke: async id => {
      if (scenario === "revoking") return new Promise<never>(() => {});
      if (scenario === "revoke-failure") return error;
      setConnections(items => items.filter(item => item.public_id !== id));
    },
  };
}
