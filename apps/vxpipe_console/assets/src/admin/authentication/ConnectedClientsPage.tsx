import { ConnectedClients } from "./ConnectedClients";
import type { AuthenticationApi } from "./authenticationApi";

export function ConnectedClientsPage({ api, onSessionExpired }: { api: AuthenticationApi; onSessionExpired?: () => void }) {
  return <ConnectedClients api={api} onSessionExpired={onSessionExpired} headingLevel={1} />;
}
