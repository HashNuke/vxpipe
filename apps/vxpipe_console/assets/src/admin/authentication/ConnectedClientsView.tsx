import { useEffect, useRef, useState } from "react";
import { Plug } from "lucide-react";
import { SetupDialog } from "../SetupDialog";
import { Button } from "../Button";
import { FormMessage } from "./FormField";
import type { ConnectedClient } from "./authenticationApi";

export type ConnectedClientsViewProps = {
  connections?: ConnectedClient[];
  loadError?: string;
  onRetry: () => void;
  onRevoke: (id: string) => Promise<string | undefined>;
  headingLevel?: 1 | 2;
  onManage?: () => void;
};

export function ConnectedClientsView({
  connections, loadError, onRetry, onRevoke, headingLevel = 2, onManage,
}: ConnectedClientsViewProps) {
  const [actionError, setActionError] = useState<string>();
  const [pending, setPending] = useState<string>();
  const [notice, setNotice] = useState<string>();
  const [proposed, setProposed] = useState<ConnectedClient>();
  const noticeRef = useRef<HTMLParagraphElement>(null);
  useEffect(() => { if (notice) noticeRef.current?.focus(); }, [notice]);
  const Heading = headingLevel === 1 ? "h1" : "h2";
  const ClientHeading = headingLevel === 1 ? "h2" : "h3";

  async function revoke(connection: ConnectedClient) {
    if (pending) return;
    setPending(connection.public_id);
    setActionError(undefined);
    setNotice(undefined);
    const error = await onRevoke(connection.public_id);
    setPending(undefined);
    if (error) {
      setActionError(error);
      return;
    }
    setProposed(undefined);
    setNotice(`Access revoked for ${connection.client_name}. Connect again from the client to restore access.`);
  }

  const panel = (
    <section aria-busy={!connections && !loadError || undefined} className={`access-connections${headingLevel === 1 ? " access-connections-page" : ""}`} aria-labelledby="connected-clients-title">
      <div inert={proposed ? true : undefined}>
      <div className="access-section-heading">
        <Heading id="connected-clients-title">{headingLevel === 1 ? "Your connections" : "Connected clients"}</Heading>
        {onManage ? <a className="access-connections-manage" href="#/account/connections" onClick={(event) => { event.preventDefault(); onManage(); }}>Manage connected clients</a> : null}
      </div>
      <p className="access-muted">MCP clients you have allowed to act on your behalf. Revoking access prevents further requests from this client.</p>
      {loadError ? <div><FormMessage error>{loadError}</FormMessage><Button onClick={onRetry}>Retry</Button></div> : null}
      {!connections && !loadError ? <p className="access-muted" role="status">Loading connections…</p> : null}
      {connections?.length === 0 ? <p className="access-muted">No connected clients.</p> : null}
      {notice ? <p className="access-message access-revoked" role="status" tabIndex={-1} ref={noticeRef}>{notice}</p> : null}
      <ul className="access-connection-list">
        {connections?.map((connection) => (
          <li key={connection.public_id}>
            <Plug className="access-connection-icon" size={22} aria-hidden />
            <div className="access-connection-info">
              <ClientHeading>{connection.client_name}</ClientHeading>
              <p className="access-muted access-connection-resource">{connection.resource}</p>
              <p className="access-muted">Connected {date(connection.inserted_at)} · Expires {date(connection.expires_at)}</p>
            </div>
            <Button className="access-revoke" disabled={pending !== undefined} aria-label={`Revoke access for ${connection.client_name}`} onClick={() => { setActionError(undefined); setProposed(connection); }}>
              {pending === connection.public_id ? "Revoking…" : "Revoke access"}
            </Button>
          </li>
        ))}
      </ul>
      </div>
      {proposed ? <SetupDialog title={`Revoke access to ${proposed.client_name}?`} busy={pending !== undefined} initialFocusSelector="[data-revoke-cancel]" onClose={() => { setProposed(undefined); setActionError(undefined); }}>
        <div className="access-revoke-confirm">
          <p>{proposed.client_name} will no longer be able to access Vxpipe on your behalf. To restore access, connect again from the client.</p>
          {actionError ? <FormMessage error>{actionError}</FormMessage> : null}
          <div className="access-actions">
            <Button data-revoke-cancel disabled={pending !== undefined} onClick={() => { setProposed(undefined); setActionError(undefined); }}>Cancel</Button>
            <Button className="access-danger" disabled={pending !== undefined} onClick={() => { void revoke(proposed); }}>{pending ? "Revoking…" : "Revoke access"}</Button>
          </div>
        </div>
      </SetupDialog> : null}
    </section>
  );
  return headingLevel === 1 ? <main className="access-page access-clients-page">{panel}</main> : panel;
}

function date(value: string): string {
  return new Date(value).toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" });
}
