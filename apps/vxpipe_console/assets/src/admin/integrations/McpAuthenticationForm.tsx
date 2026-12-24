import type { ReactNode } from "react";
import { ArrowRight, LoaderCircle } from "lucide-react";
import { validMcpUrl } from "./mcpDiscoveryApi";
import { Button } from "../Button";
import { Disclosure, Pairs, SelectField, TextField } from "./FormControls";
import { McpCredentialSummary, type McpCredentialField } from "./McpCredentialSummary";
import type { McpDirectoryEntry } from "./listedMcp";
import type { McpDiscovery } from "./mcpDiscoveryApi";
import type { OAuthGrant, OAuthPair } from "./oauthForm";

type Props = {
  endpointControl?: ReactNode;
  endpoint: string;
  selected: string;
  methodLabel: string;
  managing: boolean;
  busy: boolean;
  readOnly: boolean;
  reconnecting: boolean;
  directoryEntry?: McpDirectoryEntry;
  details: { status: "loading" | "ready" | "failed"; fields: McpCredentialField[] };
  savedGrant?: OAuthGrant;
  apiKeyHeader?: string | null;
  discoveryStatus?: "idle" | "waiting" | "checking" | "ready" | "failed";
  outcome?: McpDiscovery["outcome"];
  issuers?: string[];
  issuer?: string;
  listedOAuth?: boolean;
  manualIssuer?: boolean;
  reuseRegistration?: boolean;
  usesBrowserSignIn?: boolean;
  oauthFields?: ReactNode;
  draft?: {
    token: string; setToken: (value: string) => void;
    username: string; setUsername: (value: string) => void;
    password: string; setPassword: (value: string) => void;
    headers: OAuthPair[]; setHeaders: (values: OAuthPair[]) => void;
  };
  recoveryNotice?: string;
  error?: string;
  conflict?: "reconnect" | "manage";
  canSubmit: boolean;
  onClose: () => void;
  onSubmit: () => void;
  onEdit?: () => void;
  onCancelEdit?: () => void;
  onConflict?: () => void;
  onUrlChange?: (url: string) => void;
  onMethodChange?: (value: string) => void;
  onIssuerChange?: (value: string) => void;
  onManualIssuer?: (value: string) => void;
  onRetry?: () => void;
};

export function McpAuthenticationForm({
  endpointControl, endpoint, selected, methodLabel, managing, busy, readOnly, reconnecting,
  directoryEntry, details, savedGrant, apiKeyHeader, discoveryStatus = "idle",
  outcome, issuers = [], issuer, listedOAuth, manualIssuer, reuseRegistration, usesBrowserSignIn,
  oauthFields, draft, recoveryNotice, error, conflict, canSubmit, onClose, onSubmit, onEdit,
  onCancelEdit, onConflict, onUrlChange, onMethodChange, onIssuerChange, onManualIssuer, onRetry,
}: Props) {
  const editing = !!draft;
  const viewing = managing && !editing;
  return <form className="mcp-dialog-form" noValidate onSubmit={event => { event.preventDefault(); onSubmit(); }}>
      <div className="mcp-dialog-scroll">
        {recoveryNotice && <p className="mcp-hint mb-4" role="status">{recoveryNotice}</p>}
        <fieldset disabled={busy || readOnly} className="m-0 min-w-0 border-0 p-0">
          <section className="mcp-form-section">
            {endpointControl}
            {directoryEntry ? <>
              <div className="mcp-field"><span className="mcp-hint">MCP server URL</span><p className="break-all">{directoryEntry.endpoint}</p></div>
              {directoryEntry.setup_notes && <p className="mcp-hint whitespace-pre-wrap break-words">{directoryEntry.setup_notes}</p>}
              {(directoryEntry.setup_url || directoryEntry.documentation_url) && <div className="flex flex-wrap gap-4 text-sm">
                {directoryEntry.setup_url && <a className="underline" href={directoryEntry.setup_url} target="_blank" rel="noopener noreferrer">Setup</a>}
                {directoryEntry.documentation_url && <a className="underline" href={directoryEntry.documentation_url} target="_blank" rel="noopener noreferrer">Documentation</a>}
              </div>}
            </> : viewing ? <div className="mcp-field"><span className="mcp-hint">MCP server URL</span><p className="break-all">{endpoint}</p></div> : <TextField label="MCP server URL" type="url" disabled={reconnecting} value={endpoint} onChange={event => onUrlChange?.(event.target.value)} placeholder="https://mcp.example.com/mcp" />}
            {endpointControl && !directoryEntry && endpoint && !validMcpUrl(endpoint) &&
              <p className="mcp-hint" role="status">Enter a complete HTTPS server URL without credentials or a fragment.</p>}
            <div className={directoryEntry ? "my-2 space-y-2" : "mcp-field-note"}>
              {discoveryStatus !== "idle" && <p className="mcp-hint" role="status">{discoveryStatus === "waiting" ? "Waiting to check URL…" : discoveryStatus === "checking" ? "Checking MCP server and OAuth settings…" : discoveryStatus === "failed" || outcome === "unknown" ? listedOAuth ? "Could not discover OAuth settings. Check the authorization server URL, or retry." : "Could not discover settings. Choose authentication manually, or retry." : outcome === "partial" ? "Some OAuth settings could not be discovered. Check the authorization server or retry." : outcome === "unsupported_oauth" ? "This server does not support the OAuth security requirements needed to connect." : outcome === "issuer_required" ? "Choose an authorization server to continue discovery." : outcome === "anonymous" ? "Server accepts connections without authentication." : "OAuth settings discovered."}</p>}
              {(discoveryStatus === "failed" || outcome === "unknown" || outcome === "partial") && <Button type="button" onClick={onRetry}>Retry discovery</Button>}
            </div>
            {issuers.length > 1 && <SelectField label="Authorization server" value={issuer ?? ""} onChange={value => onIssuerChange?.(value)}><option value="" disabled>Select authorization server</option>{issuers.map(value => <option key={value} value={value}>{value}</option>)}</SelectField>}
            {listedOAuth && (manualIssuer || discoveryStatus === "failed" || ["unknown", "partial"].includes(outcome ?? "")) && <TextField label="Authorization server URL" type="url" maxLength={2048} value={issuer ?? ""} onChange={event => { onManualIssuer?.(event.target.value); }} placeholder="https://auth.example.com" />}
          </section>
          <section className="mcp-form-section">{!managing && <h3>Authentication</h3>}
            {viewing ? <div className="mcp-auth-type-row"><dl className="mcp-field">
              <dt className="mcp-hint">Authentication type</dt>
              <dd>{methodLabel}</dd>
              {savedGrant && <>
                <dt className="mcp-hint">Grant type</dt>
                <dd>{savedGrant === "client_credentials" ? "Client credentials" : "Authorization code"}</dd>
              </>}
            </dl>
              {onEdit && <Button type="button" variant="ghost" aria-label="Edit authentication" onClick={onEdit}>Edit</Button>}
            </div> : directoryEntry ? (endpointControl && selected === "bearer" ? null : <p className="mcp-hint">{methodLabel}</p>) : <SelectField label="Authentication Type" value={selected} onChange={value => onMethodChange?.(value)}>
              <option value="" disabled>Select authentication type</option>
              <option value="cimd">OAuth - CIMD</option><option value="dcr">OAuth - DCR</option><option value="own_client">OAuth - Own client</option>
              <option value="bearer">Bearer token</option><option value="headers">Custom headers</option><option value="basic">HTTP Basic</option><option value="none">No authentication</option>
            </SelectField>}
            {viewing && selected !== "none" && (details.status === "ready"
              ? <McpCredentialSummary fields={details.fields} apiKey={!!apiKeyHeader} />
              : <p className="mcp-hint" role="status">{details.status === "loading" ? "Loading credential details…" : "Credential details unavailable."}</p>)}
            {editing && reuseRegistration && <p className="mcp-hint">Sign in again using the saved client registration.</p>}
            {oauthFields}
            {editing && selected === "bearer" && <TextField label="Bearer token" secret value={draft.token} onChange={event => draft.setToken(event.target.value)} />}
            {editing && selected === "basic" && <><TextField label="Username" value={draft.username} onChange={event => draft.setUsername(event.target.value)} autoComplete="off" /><TextField label="Password" secret value={draft.password} onChange={event => draft.setPassword(event.target.value)} /></>}
            {editing && selected === "headers" && (apiKeyHeader ? <TextField label={apiKeyHeader} secret value={draft.token} onChange={event => draft.setToken(event.target.value)} /> : <Pairs label="Request headers" singular="Header" pairs={draft.headers} onChange={draft.setHeaders} secret />)}
            {!directoryEntry && editing && (selected === "bearer" || selected === "basic") && <Disclosure title="Additional MCP request headers"><Pairs label="Request headers" singular="Header" pairs={draft.headers} onChange={draft.setHeaders} secret /></Disclosure>}
          </section>
        </fieldset>
        {error && <p className="mcp-error" role="alert">{error}</p>}
        {conflict && <div role="status" className="mcp-field-note"><p className="mcp-hint">{conflict === "reconnect" ? "This server was disconnected. Review its saved settings to reconnect it." : "This server is already connected. Open its current settings to manage it."}</p><Button type="button" disabled={busy} onClick={onConflict}>{conflict === "reconnect" ? "Review reconnect" : "Manage existing connection"}</Button></div>}
        {busy && <p role="status" className="mcp-hint"><LoaderCircle className="mcp-spinner inline" size={16} aria-hidden /> Checking authentication and discovering tools…</p>}
      </div>
      {managing ? !readOnly && <div className="mcp-auth-actions flex-wrap gap-2 px-6 pb-6">
        {editing && <Button type="button" disabled={busy} onClick={onCancelEdit}>Cancel changes</Button>}
        <Button type="submit" className={editing ? "mcp-primary" : undefined} disabled={busy || !canSubmit}>{busy ? "Checking…" : editing ? (usesBrowserSignIn ? "Continue to sign in" : "Save changes") : "Test connection"}</Button></div> : <footer className="mcp-dialog-footer"><Button type="button" disabled={busy} onClick={onClose}>Cancel</Button>{!readOnly && <Button type="submit" className="mcp-primary" disabled={busy || !canSubmit}>{busy ? "Connecting…" : reconnecting ? "Reconnect" : "Connect"}<ArrowRight size={15} aria-hidden /></Button>}</footer>}
    </form>;
}
