import { useEffect, useState } from "react";
import { ConnectedClientsView } from "./ConnectedClientsView";
import { type AuthenticationApi, type ConnectedClient, isSessionExpired } from "./authenticationApi";

export function ConnectedClients({ api, onSessionExpired, headingLevel = 2, onManage }: {
  api: AuthenticationApi;
  onSessionExpired?: () => void;
  headingLevel?: 1 | 2;
  onManage?: () => void;
}) {
  const [connections, setConnections] = useState<ConnectedClient[]>();
  const [loadError, setLoadError] = useState<string>();
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    let current = true;
    api.connectedClients().then(({ connections }) => {
      if (current) setConnections(connections);
    }).catch((error: unknown) => {
      if (!current) return;
      if (isSessionExpired(error)) onSessionExpired?.();
      setLoadError(error instanceof Error ? error.message : "Connections could not be loaded. Try again.");
    });
    return () => { current = false; };
  }, [api, attempt, onSessionExpired]);

  async function revoke(id: string) {
    try {
      await api.revokeConnectedClient(id);
      setConnections(items => items?.filter(item => item.public_id !== id));
    } catch (error: unknown) {
      if (isSessionExpired(error)) onSessionExpired?.();
      return error instanceof Error ? error.message : "Access could not be revoked. Try again.";
    }
  }

  return <ConnectedClientsView connections={connections} loadError={loadError}
    headingLevel={headingLevel} onManage={onManage} onRevoke={revoke}
    onRetry={() => { setLoadError(undefined); setAttempt(value => value + 1); }} />;
}
