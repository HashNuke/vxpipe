import { ConnectionIcon } from "../ConnectionIcon";
import { Fragment, useState } from "react";
import { CheckCheck, CircleAlert } from "lucide-react";
import { Button } from "../Button";
import { ServiceLogo } from "../ServiceLogo";
import { capabilityLabels, type SetupProvider } from "../setupCatalog";
import { DirectorySkeleton } from "./DirectorySkeleton";
import type { IntegrationPagination } from "./inventoryApi";

export type DirectoryRow = {
  id: string;
  name: string;
  provider?: SetupProvider["id"];
  capabilities: SetupProvider["capabilities"];
  summary: string;
  logoUrl?: string;
  connect?: () => void;
  removing?: boolean;
  connections: { name: string; connected: boolean; edit?: () => void; remove?: () => void }[];
  mcpConnections: {
    id: string;
    serverName: string;
    connected: boolean;
    inherited: boolean;
    inheritedReadOnly: boolean;
    open: () => void;
    connectTenant?: () => void;
  }[];
};

export function DirectoryResults({
  items, sectionName, status, connected, pagination, selectCursor, onRetry, hasSipRows, removing,
}: {
  items?: DirectoryRow[];
  sectionName: string;
  status: "loading" | "ready" | "error" | "expired" | "invalid-page" | "missing";
  connected: boolean;
  pagination?: IntegrationPagination | null;
  selectCursor: (cursor: string | null) => void;
  onRetry: () => void;
  hasSipRows?: boolean;
  removing?: boolean;
}) {
  const busy = status === "loading";
  return <>
    {status === "error" && <div className="directory-message" role="alert"><div><strong>{items ? "This page could not be loaded" : "Connection status unavailable"}</strong><p>{items ? "Your current results are still shown." : "Retry to load integrations and their current connection status."}</p></div><Button onClick={onRetry}>{items ? "Retry page" : "Retry connections"}</Button></div>}
    {status === "expired" && <div className="directory-message" role="alert"><span>This directory page has expired.</span><Button onClick={() => selectCursor(null)}>Start from first page</Button></div>}
    {status === "invalid-page" && <div className="directory-message" role="alert"><span>This page link is no longer valid for these results.</span><Button onClick={() => selectCursor(null)}>Start from first page</Button></div>}
    {status === "missing" && <div className="directory-message" role="alert">This integration category is unavailable. Choose another category.</div>}
    {busy && !items && <DirectorySkeleton />}
    {items && <section className="service-directory-group" aria-label={sectionName}>
      <h2>{sectionName}</h2>
      {items.length === 0 ? hasSipRows ? null : <div className="service-directory-empty" role="status"><h3>{connected ? "No connected integrations" : "No matching integrations"}</h3><p>{connected ? "Browse AI models or Telephony to connect an integration." : "Try a different search or category."}</p></div> : <div className="service-directory-list">{items.map(item => {
        const native = item.provider;
        return <article className="service-directory-row" aria-label={item.name} key={item.id}>
          {native ? <ServiceLogo key={item.logoUrl ?? native} provider={native} name={item.name} logoUrl={item.logoUrl} /> : <DirectoryLogo key={item.logoUrl ?? "none"} url={item.logoUrl} />}
          <div className="service-directory-name"><h3>{item.name}</h3>{native && item.capabilities.length > 0 ? <div className="setup-tags service-directory-capabilities">{item.capabilities.map(capability => <span key={capability}>{capabilityLabels[capability]}</span>)}</div> : <p>{item.summary}</p>}</div>
          <div className="directory-row-actions">{item.mcpConnections.map(connection => {
            const { inheritedReadOnly } = connection;
            return <Fragment key={connection.id}>
            {connection.inherited && <span>Inherited from platform</span>}
            <span className="setup-service-status" title={connection.connected ? "Connected" : "Reconnect required"}>{connection.connected ? <CheckCheck size={18} aria-hidden /> : <CircleAlert size={18} aria-hidden />}<span className="sr-only">{connection.connected ? "Connected" : "Reconnect required"}</span></span>
            {connection.connectTenant && <Button disabled={status !== "ready"} aria-label={`Connect tenant account for ${connection.serverName}`} onClick={connection.connectTenant}>Connect tenant account</Button>}
            <Button disabled={status !== "ready"} aria-label={`${inheritedReadOnly ? "View" : "Manage"} ${connection.serverName}`} onClick={connection.open}>{inheritedReadOnly ? "View" : "Manage"}</Button>
          </Fragment>;})}{item.connections.map(connection => <Fragment key={`${item.provider}:${connection.name}`}>
            {connection.connected ? <span className="setup-service-status" title="Connected"><CheckCheck size={18} aria-hidden /><span className="sr-only">Connected</span></span> : <span className="mcp-status-warning directory-attention"><CircleAlert size={16} aria-hidden />Reconnect required</span>}
            <Button disabled={!connection.edit || removing || status !== "ready"} aria-label={`Edit ${item.name}${item.connections.length > 1 ? ` (${connection.name})` : ""}`} onClick={connection.edit}>{item.connections.length > 1 ? `Edit ${connection.name}` : "Edit"}</Button>
          {connection.remove && <Button variant="ghost" disabled={removing || status !== "ready"} aria-label={`Remove ${item.name} (${connection.name}) credentials`} onClick={connection.remove}>{item.removing ? "Removing…" : "Remove"}</Button>}
          </Fragment>)}{item.connections.length === 0 && (item.mcpConnections.length === 0 || item.connect) && <>
            <Button disabled={!item.connect || status !== "ready"} aria-label={`Connect ${item.name}`} onClick={item.connect}>Connect</Button>
          </>}</div>
        </article>;
      })}</div>}
    </section>}
    {pagination && <nav className="mt-6 flex items-center justify-between gap-4" aria-label="Directory pages"><span className="text-sm text-[var(--admin-muted)]">{pagination.start}–{pagination.end} of {pagination.total}</span><div className="flex gap-2"><Button disabled={busy || !pagination.previous} onClick={() => selectCursor(pagination?.previous ?? null)}>Previous</Button><Button disabled={busy || !pagination.next} onClick={() => selectCursor(pagination?.next ?? null)}>Next</Button></div></nav>}
  </>;
}

function DirectoryLogo({ url }: { url?: string }) {
  const [failed, setFailed] = useState(false);
  return url && !failed
    ? <img src={url} alt="" className="size-10 object-contain" referrerPolicy="no-referrer" onError={() => setFailed(true)} />
    : <ConnectionIcon size={40} />;
}
