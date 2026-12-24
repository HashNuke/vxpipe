import { mcpApiPrefix } from "./mcpOwner";
import { useEffect, useRef, useState } from "react";
import { McpAuthenticationForm } from "./McpAuthenticationForm";
import { parseCredentialFields, type McpCredentialField } from "./McpCredentialSummary";
import { McpDialogView } from "./McpDialogView";
import { useMcpDiscovery } from "./useMcpDiscovery";
import { validMcpUrl } from "./mcpDiscoveryApi";
import { OAuthFields } from "./OAuthFields";
import type { OAuthDraft } from "./oauthDraft";
import { oauthDefaults, oauthProblem, oauthRequest, type ClientAuthentication, type OAuthGrant, type OAuthMethod, type OAuthValues } from "./oauthForm";
import type { McpConnection } from "./inventoryApi";
import { listedMethod, type McpListing } from "./listedMcp";
import { listedOAuthMethod, listedOAuthRequest } from "./listedOAuthForm";
import { conflictUrl, parseConflictConnection, parseMcpConflict, type McpConflict } from "./mcpConflict";
import type { IntegrationFetch } from "./useInventory";

type Method = "" | "none" | "bearer" | "headers" | "basic" | OAuthMethod;
type Header = { id: number; name: string; value: string };
type SavedOAuth = { registrationMethod: OAuthMethod; grant: OAuthGrant; clientAuth: ClientAuthentication };
export type OAuthHandoff = { authorizationUrl: string; attemptId: string; connectionId: string };
const authorize = (handoff: OAuthHandoff) => window.location.assign(handoff.authorizationUrl);
export function CustomMcpDialog({ setupTitle, endpointControl, tenantKey, tenantName = "", csrfToken, fetchImpl, onSessionExpired, onClose, onConnected, connection, listing, onAuthorize = authorize, returnTo, initialDraft, recoveryNotice, onOpenConnection, allowTenantOverride, tenantAccountEndpoint }: {
  connection?: McpConnection; tenantKey: string | null; csrfToken: string; fetchImpl: IntegrationFetch; onSessionExpired: () => void;
  listing?: McpListing; setupTitle?: string; endpointControl?: React.ReactNode;
  onClose: () => void; onConnected: () => void;
  onAuthorize?: (handoff: OAuthHandoff, draft: OAuthDraft) => void; returnTo?: string; initialDraft?: OAuthDraft; recoveryNotice?: string;
  onOpenConnection?: (connection: McpConnection) => void;
  allowTenantOverride?: boolean;
  tenantName?: string;
  tenantAccountEndpoint?: string;
}) {
  const inheritedPlatform = connection?.ownerScope === "platform" && tenantKey !== null;
  const [override, setOverride] = useState(false);
  const overriding = override && !!inheritedPlatform && !!allowTenantOverride;
  const activeConnection = overriding ? undefined : connection;
  const currentListing = overriding ? undefined : listing ?? initialDraft?.listing;
  const reconnecting = activeConnection?.status === "revoked";
  const directoryEntry = activeConnection?.directoryEntry ?? currentListing?.entry;
  const listedOAuth = directoryEntry?.authentication.type === "oauth2";
  const [endpoint, setEndpoint] = useState(directoryEntry?.endpoint ?? initialDraft?.endpoint ?? connection?.endpoint ?? tenantAccountEndpoint ?? "");
  const [revision, setRevision] = useState(0);
  const [method, setMethod] = useState<Method>(initialDraft?.method ?? (connection?.authMethod === "oauth" ? "" : connection?.authMethod ?? "") as Method);
  const [issuer, setIssuer] = useState<string | undefined>(initialDraft?.issuer);
  const [manualIssuer, setManualIssuer] = useState(false);
  const [token, setToken] = useState("");
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [headers, setHeaders] = useState<Header[]>([]);
  const [oauthEdits, setOAuthEdits] = useState<Partial<OAuthValues>>(initialDraft ? { grant: "authorization_code", ...(initialDraft.clientAuth ? { clientAuth: initialDraft.clientAuth } : {}) } : {});
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [conflict, setConflict] = useState<McpConflict | null>(null);
  const [saved, setSaved] = useState(activeConnection);
  const [savedOAuth, setSavedOAuth] = useState<SavedOAuth | null>(null);
  const [replaceCredentials, setReplaceCredentials] = useState(!activeConnection || reconnecting || !!initialDraft);
  const [credentialFields, setCredentialFields] = useState<McpCredentialField[]>([]);
  const [tools, setTools] = useState<string[]>([]);
  const [toolsStatus, setToolsStatus] = useState<"loading" | "ready" | "failed">("loading");
  const [toolsRevision, setToolsRevision] = useState(0);
  const readOnly = activeConnection?.canEdit === false;
  const connectionUrl = `${mcpApiPrefix(tenantKey)}/mcp-connections${activeConnection ? `/${encodeURIComponent(activeConnection.id)}` : ""}`;
  function startTenantOverride() {
    setOverride(true); setSaved(undefined); setReplaceCredentials(true); setMethod("");
    clearCredentials(); setError(""); setConflict(null);
  }
  useEffect(() => {
    if (!activeConnection || reconnecting) return;
    const controller = new AbortController();
    setToolsStatus("loading");
    fetchImpl(connectionUrl, { credentials: "same-origin", headers: { accept: "application/json" }, signal: controller.signal })
      .then(async response => {
        if (controller.signal.aborted) return;
        if (response.status === 401) { onSessionExpired(); return; }
        if (!response.ok) throw new Error("Details unavailable");
        const body = await response.json();
        if (body?.connection?.id !== activeConnection.id || !Array.isArray(body.connection.tools) ||
          !body.connection.tools.every((tool: unknown) => !!tool && typeof tool === "object" && "name" in tool && typeof tool.name === "string")) throw new Error("Invalid tools");
        if (!controller.signal.aborted) { setTools(body.connection.tools.map((tool: { name: string }) => tool.name)); setSavedOAuth(parseSavedOAuth(body.connection.oauth)); setCredentialFields(parseCredentialFields(body.connection.credential_fields)); setToolsStatus("ready"); }
      }).catch(() => { if (!controller.signal.aborted) setToolsStatus("failed"); });
    return () => controller.abort();
  }, [activeConnection, connectionUrl, fetchImpl, onSessionExpired, toolsRevision, reconnecting]);
  const pending = useRef<AbortController | null>(null);
  useEffect(() => () => pending.current?.abort(), []);
  const discovery = useMcpDiscovery({ tenantKey, csrfToken, endpoint, revision: String(revision), issuer,
    ...(!saved && currentListing ? { listing: currentListing.reference, endpoint_choice: currentListing.choice } : {}),
    ...(saved && listedOAuth ? { connection: { connection_id: saved.id, generation: saved.generation } } : {}),
    active: !readOnly && (listedOAuth ? !saved || replaceCredentials : !directoryEntry && (!saved || endpoint !== saved.endpoint || (replaceCredentials && (saved.authMethod === "oauth" || ["cimd", "dcr", "own_client"].includes(method))))), fetchImpl, onSessionExpired });
  const savedMethod: Method = saved?.authMethod === "oauth" ? savedOAuth?.registrationMethod ?? "" : (saved?.authMethod ?? "") as Method;
  const selected = directoryEntry ? listedOAuth ? saved && !replaceCredentials ? savedMethod : listedOAuthMethod(discovery.data?.listing ?? directoryEntry, discovery.data) : listedMethod(directoryEntry) : method || (endpoint === saved?.endpoint ? savedMethod : "") || discovery.data?.suggestedMethod || "";
  const apiKeyHeader = directoryEntry?.authentication.type === "api_key" ? directoryEntry.authentication.header_name : null;
  const oauthMethod = selected === "cimd" || selected === "dcr" || selected === "own_client" ? selected : null;
  const oauthValues = { ...oauthDefaults(endpoint, discovery.data), ...oauthEdits, ...(listedOAuth ? { grant: "authorization_code" as const } : {}) };
  const usesBrowserSignIn = !!oauthMethod && (oauthMethod !== "own_client" || oauthValues.grant === "authorization_code");
  const methodLabel = apiKeyHeader ? "API key" : selected === "bearer" ? "Bearer token" : selected === "basic" ? "HTTP Basic" : selected === "headers" ? "Custom headers" : selected === "none" ? "No authentication" : selected === "own_client" ? "OAuth · Registered client" : selected === "cimd" ? "OAuth · CIMD" : selected === "dcr" ? "OAuth · Dynamic client registration" : "OAuth";
  const managing = !!saved && !reconnecting;
  const clientAuthConfirmed = !listedOAuth || oauthEdits.clientAuth !== undefined;
  const reuseRegistration = !!(listedOAuth && discovery.data?.oauthRegistration?.reusable);

  function clearCredentials() { setToken(""); setUsername(""); setPassword(""); setHeaders([]); setOAuthEdits({}); }
  function changeUrl(value: string) {
    setReplaceCredentials(true); setEndpoint(value); setRevision(value => value + 1); setIssuer(undefined); setMethod(""); clearCredentials(); setError(""); setConflict(null);
  }
  function changeMethod(value: string) {
    if (value === selected) return;
    setReplaceCredentials(true); setMethod(value as Method); clearCredentials(); setError(""); setConflict(null);
    if (value === "headers") setHeaders([{ id: 1, name: "X-API-Key", value: "" }]);
  }
  function changeIssuer(value: string) { setIssuer(value || undefined); clearCredentials(); setError(""); setConflict(null); }
  function replaceSavedCredentials(value: boolean) {
    setReplaceCredentials(value); clearCredentials(); setError(""); setConflict(null);
    if (!value && saved) {
      setEndpoint(saved.endpoint); setMethod(savedMethod); setIssuer(undefined); setManualIssuer(false);
    }
    if (value && savedOAuth) setOAuthEdits({ grant: savedOAuth.grant, clientAuth: savedOAuth.clientAuth });
  }
  async function connect(catalogOnly = false) {
    if (catalogOnly && reconnecting) return;
    const refreshTools = catalogOnly || !!(saved?.authMethod === "oauth" && !replaceCredentials && endpoint === saved.endpoint);
    if (readOnly || busy || (!refreshTools && (!selected || !validMcpUrl(endpoint)))) return;
    if (!refreshTools && oauthMethod) {
      if (listedOAuth && oauthMethod === "own_client" && !clientAuthConfirmed) { setError("Choose the authentication method used when this OAuth client was registered."); return; }
      const problem = reuseRegistration && oauthMethod === "dcr" && discovery.data?.oauthClient ? null : oauthProblem(oauthMethod, oauthValues, discovery.data);
      if (problem) { setError(problem); return; }
    }
    if (!refreshTools && replaceCredentials && ((selected === "bearer" && !token) || (selected === "basic" && (!username || !password)) ||
      (selected === "headers" && (apiKeyHeader ? !token : !headers.length)) || headers.some(header => !header.name || !header.value))) {
      setError("Complete the credentials for the selected authentication type."); return;
    }
    const extra = headers.length ? { headers: headers.map(({ name, value }) => ({ name, value })) } : {};
    const credentials = selected === "none" ? {} : selected === "bearer" ? { token, ...extra } : selected === "basic" ? { username, password, ...extra } : apiKeyHeader ? { headers: [{ value: token }] } : extra;
    const browserOAuth = !refreshTools && usesBrowserSignIn;
    if (browserOAuth && saved && endpoint !== saved.endpoint) {
      setError("To use a different server URL with OAuth, connect it as a new MCP."); return;
    }
    const requestUrl = browserOAuth ? saved ? `${connectionUrl}/oauth` : `${mcpApiPrefix(tenantKey)}/mcp-oauth` : reconnecting ? `${connectionUrl}/reconnect` : connectionUrl;
    const requestBody = refreshTools && saved ? { generation: saved.generation, refresh_tools: true } : oauthMethod ? {
      ...(listedOAuth ? listedOAuthRequest(oauthMethod, String(revision), reuseRegistration ? { ...oauthValues, initialAccessToken: "" } : oauthValues, issuer, saved ? undefined : currentListing?.reference) : oauthRequest(oauthMethod, endpoint, String(revision), oauthValues, issuer)),
      ...(saved ? { generation: saved.generation } : {}), ...(!saved && currentListing?.choice ? { endpoint_choice: currentListing.choice } : {}), ...(browserOAuth && returnTo ? { return_to: returnTo } : {}),
    } : { ...(directoryEntry ? (!saved && currentListing ? { listing: currentListing.reference, endpoint_choice: currentListing.choice } : {}) : { endpoint, auth_method: selected }),
      ...(replaceCredentials ? { credentials } : {}), ...(saved ? { generation: saved.generation } : {}) };
    const controller = new AbortController(); pending.current = controller;
    setBusy(true); setError(""); setConflict(null);
    try {
      const response = await fetchImpl(requestUrl, {
        method: browserOAuth || reconnecting ? "POST" : saved ? "PATCH" : "POST", credentials: "same-origin", signal: controller.signal,
        headers: { accept: "application/json", "content-type": "application/json", "x-csrf-token": csrfToken },
        body: JSON.stringify(requestBody),
      });
      if (controller.signal.aborted) return;
      if (response.status === 401) { onSessionExpired(); return; }
      if (!response.ok) {
        const errorBody = await response.json().catch(() => null);
        if (controller.signal.aborted) return;
        if (response.status === 429) { setError("Connection is busy. Wait a moment, then retry."); return; }
        const proposal = response.status === 409 && !saved && onOpenConnection ? parseMcpConflict(errorBody) : null;
        if (proposal) { setConflict(proposal); return; }
        if (currentListing && !saved) {
          if (["mcp_listing_unavailable", "invalid_mcp_listing"].includes(errorBody?.error?.code)) {
            setError("This directory entry changed or is unavailable. Close this dialog and select it again from the directory."); return;
          }
        }
        setError(response.status === 409 && saved ? "This connection changed since you opened it. Close and reopen to load the latest settings." : response.status === 409 ? "This server is already connected. Close this dialog to manage its connection." : "Could not connect. Check the credentials and retry."); return;
      }
      const body = await response.json();
      if (browserOAuth) {
        const handoff = parseHandoff(body);
        if (!controller.signal.aborted) {
          const draft: OAuthDraft = { endpoint, method: oauthMethod!, ...(issuer ? { issuer } : {}),
            ...(oauthMethod === "own_client" ? { clientAuth: oauthValues.clientAuth } : {}), ...(saved ? { generation: saved.generation } : {}),
            ...(!saved && currentListing ? { listing: currentListing } : {}) };
          clearCredentials(); onAuthorize(handoff, draft);
        }
        return;
      }
      if (typeof body?.connection?.id !== "string" || typeof body?.connection?.generation !== "number") throw new Error("Invalid connection response");
      if (!controller.signal.aborted) {
        if (!refreshTools) { clearCredentials(); setMethod(selected); }
        if (saved && !reconnecting) {
          setSaved({ ...saved, endpoint: refreshTools ? saved.endpoint : endpoint, authMethod: refreshTools ? saved.authMethod : oauthMethod ? "oauth" : selected, generation: body.connection.generation });
          if (!refreshTools) {
            setReplaceCredentials(false);
            if (oauthMethod) setSavedOAuth({ registrationMethod: oauthMethod, grant: oauthValues.grant, clientAuth: oauthValues.clientAuth });
          }
          setToolsRevision(value => value + 1);
        }
        else onConnected();
      }
    } catch { if (!controller.signal.aborted) setError("Could not connect. Check the URL and credentials, then retry."); }
    finally { if (!controller.signal.aborted) setBusy(false); }
  }

  async function openConflict() {
    if (!conflict || !onOpenConnection || busy || readOnly) return;
    const controller = new AbortController(); pending.current = controller;
    setBusy(true); setError("");
    try {
      const response = await fetchImpl(conflictUrl(tenantKey, conflict), { credentials: "same-origin", headers: { accept: "application/json" }, signal: controller.signal });
      if (controller.signal.aborted) return;
      if (response.status === 401) { onSessionExpired(); return; }
      if (!response.ok) throw new Error("Connection unavailable");
      const current = parseConflictConnection(await response.json(), tenantKey, conflict);
      if (!controller.signal.aborted) { clearCredentials(); onOpenConnection(current); }
    } catch { if (!controller.signal.aborted) setError("Could not load this connection. Retry, or close this dialog and load current integrations."); }
    finally { if (!controller.signal.aborted) setBusy(false); }
  }

  async function disconnect() {
    if (!saved || readOnly || busy) return;
    const controller = new AbortController(); pending.current = controller;
    setBusy(true); setError("");
    try {
      const response = await fetchImpl(connectionUrl, { method: "DELETE", credentials: "same-origin", signal: controller.signal,
        headers: { "content-type": "application/json", "x-csrf-token": csrfToken }, body: JSON.stringify({ generation: saved.generation }) });
      if (controller.signal.aborted) return;
      if (response.status === 401) { onSessionExpired(); return; }
      if (!response.ok) throw new Error("Disconnect failed");
      onConnected();
    } catch { if (!controller.signal.aborted) setError("Could not disconnect. Reload the connection and retry."); }
    finally { if (!controller.signal.aborted) setBusy(false); }
  }

  const form = <McpAuthenticationForm endpointControl={endpointControl}
    endpoint={endpoint} selected={selected} methodLabel={methodLabel} managing={managing}
    busy={busy} readOnly={readOnly} reconnecting={reconnecting}
    directoryEntry={directoryEntry} details={{ status: toolsStatus, fields: credentialFields }}
    savedGrant={savedOAuth?.registrationMethod === "own_client" && saved?.authMethod === "oauth" ? savedOAuth.grant : undefined}
    apiKeyHeader={apiKeyHeader} discoveryStatus={discovery.status} outcome={discovery.data?.outcome}
    issuers={discovery.data?.issuers} issuer={issuer} listedOAuth={listedOAuth} manualIssuer={manualIssuer}
    reuseRegistration={reuseRegistration} usesBrowserSignIn={usesBrowserSignIn}
    draft={replaceCredentials ? { token, setToken, username, setUsername, password, setPassword, headers, setHeaders } : undefined}
    recoveryNotice={recoveryNotice} error={error} conflict={conflict?.kind}
    canSubmit={!!selected && validMcpUrl(endpoint)} onClose={onClose} onSubmit={() => connect()}
    onEdit={readOnly ? undefined : () => replaceSavedCredentials(true)}
    onCancelEdit={() => replaceSavedCredentials(false)} onConflict={openConflict}
    onUrlChange={changeUrl} onMethodChange={changeMethod} onIssuerChange={changeIssuer}
    onManualIssuer={value => { setManualIssuer(true); changeIssuer(value); }} onRetry={discovery.retry}
    oauthFields={replaceCredentials && oauthMethod && !reuseRegistration && <OAuthFields method={oauthMethod} values={oauthValues} discovery={discovery.data}
              listed={listedOAuth} clientAuthConfirmed={clientAuthConfirmed}
              issuer={issuer ?? (typeof discovery.data?.oauth?.issuer === "string" ? discovery.data.oauth.issuer : "")}
              onIssuerChange={changeIssuer} onChange={patch => setOAuthEdits(current => ({ ...current, ...patch }))} />}
  />;
  const title = reconnecting ? `Reconnect ${saved?.serverName}` : saved?.serverName ?? setupTitle ?? (directoryEntry ? `Connect ${directoryEntry.name}` : overriding || tenantAccountEndpoint ? "Connect tenant account" : "Connect MCP");
  const inherited = inheritedPlatform && !overriding;
  return <McpDialogView title={title} busy={busy} onClose={onClose} form={form} error={error}
    inherited={!!inherited}
    scope={tenantKey === null || inherited ? { kind: "platform" } : { kind: "tenant", tenantKey, tenantName }}
    management={managing ? {
      status: toolsStatus, tools, editing: replaceCredentials,
      refresh: readOnly ? undefined : () => connect(true),
      retry: () => setToolsRevision(value => value + 1),
      override: inherited && allowTenantOverride ? startTenantOverride : undefined,
      disconnect: readOnly ? undefined : disconnect,
    } : undefined} />;
}

function parseHandoff(value: unknown): OAuthHandoff {
  if (!value || typeof value !== "object" || !("authorization_url" in value) || !("attempt_id" in value) || !("connection_id" in value) ||
    typeof value.authorization_url !== "string" || value.authorization_url.length > 32768 ||
    typeof value.attempt_id !== "string" || !/^[a-zA-Z0-9_-]{1,128}$/.test(value.attempt_id) ||
    typeof value.connection_id !== "string" || !/^[a-zA-Z0-9_-]{1,128}$/.test(value.connection_id)) throw new Error("Invalid OAuth handoff");
  const url = new URL(value.authorization_url);
  if (url.protocol !== "https:" || !url.hostname || url.username || url.password || url.hash) throw new Error("Invalid authorization URL");
  return { authorizationUrl: value.authorization_url, attemptId: value.attempt_id, connectionId: value.connection_id };
}

function parseSavedOAuth(value: unknown): SavedOAuth | null {
  if (!value || typeof value !== "object" || !("registration_method" in value) || !("grant_type" in value) || !("auth_method" in value) ||
    !["cimd", "dcr", "own_client"].includes(String(value.registration_method)) ||
    !["authorization_code", "client_credentials"].includes(String(value.grant_type)) ||
    !["none", "client_secret_basic", "client_secret_post", "private_key_jwt"].includes(String(value.auth_method))) return null;
  return { registrationMethod: value.registration_method as OAuthMethod, grant: value.grant_type as OAuthGrant, clientAuth: value.auth_method as ClientAuthentication };
}
