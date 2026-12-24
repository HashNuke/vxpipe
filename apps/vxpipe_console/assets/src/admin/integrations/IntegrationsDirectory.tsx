import { EditorTheme } from "../flowEditor/EditorTheme";
import { AccountForm } from "./SipAccountDialog";
import { SipAccountRows } from "./SipAccountRows";
import { mcpApiPrefix, servicesPath } from "./mcpOwner";
import { useEffect, useState } from "react";
import { useLocation, useNavigate } from "react-router";
import { DirectoryResults, type DirectoryRow } from "./DirectoryResults";
import { OAuthRecoveryNotice } from "./OAuthRecoveryNotice";
import type { SetupProviderId } from "../setupCatalog";
import { localCategories } from "./directoryCategories";
import { DirectoryFrame } from "./DirectoryFrame";
import { integrationQuery, type IntegrationConnection, type McpConnection } from "./inventoryApi";
import { useSipAccounts } from "./useSipAccounts";
import { McpSetupDialog } from "./McpSetupDialog";
import { useIntegrationCategories } from "./useIntegrationCategories";
import { useInventory, type IntegrationFetch } from "./useInventory";
import { useOAuthReturn, type RestoredMcpDialog } from "./useOAuthReturn";
import type { EndpointSetup, McpListing } from "./listedMcp";

const defaultFetch: IntegrationFetch = (input, init) => window.fetch(input, init);
const sessionExpired = () => window.location.assign("/auth/login");
export function IntegrationsDirectory({ tenantKey, actorId, onAuthorizationRedirect, fetchImpl = defaultFetch, onSessionExpired = sessionExpired, onManage, onRemove, removingProvider, revision, csrfToken = "", canEdit = false, canEditApplications = canEdit, canManageMcps = false }: {
  actorId?: string; onAuthorizationRedirect?: (url: string) => void;
  csrfToken?: string; canEdit?: boolean; canEditApplications?: boolean; canManageMcps?: boolean; tenantKey: string | null; fetchImpl?: IntegrationFetch; onSessionExpired?: () => void;
  onManage: (provider: SetupProviderId, connection?: IntegrationConnection) => void;
  onRemove?: (provider: SetupProviderId, bindingName: string) => void; removingProvider?: SetupProviderId | null; revision?: unknown;
}) {
  const location = useLocation();
  const navigate = useNavigate();
  const base = servicesPath(tenantKey);
  const prefix = mcpApiPrefix(tenantKey);
  const params = new URLSearchParams(location.search);
  const search = (params.get("q") ?? "").slice(0, 200);
  const pathCategory = location.pathname.startsWith(`${base}/`) ? location.pathname.slice(base.length + 1) : "connected";
  const category = search.trim() ? "search" : /^[a-z][a-z0-9-]{0,63}$/.test(pathCategory) ? pathCategory : "connected";
  const sip = useSipAccounts(tenantKey, fetchImpl, csrfToken, canEdit, category, search, onSessionExpired);
  const cursor = category === "connected" ? null : params.get("cursor");
  const [searchInput, setSearchInput] = useState(search);
  const [mcpDialog, setMcpDialog] = useState<(RestoredMcpDialog & { listing?: McpListing; endpointSetup?: EndpointSetup; tenantAccountEndpoint?: string }) | null>(null);
  const [retry, setRetry] = useState(0);
  const categoryMode = tenantKey === null ? null : category === "connected" ? "cached" : "browse";
  const { categories, categoriesFailed, loadingCategories, refreshCategories } =
    useIntegrationCategories(prefix, categoryMode, fetchImpl, onSessionExpired);
  const query = integrationQuery(category, search, cursor);
  const context = `${prefix}:${category}:${search}`;
  const state = useInventory(`${prefix}/integrations?${query}`, context, tenantKey, fetchImpl, onSessionExpired, revision, retry, cursor);
  const data = state.data;
  const [lastTenant, setLastTenant] = useState(data?.tenant);
  useEffect(() => {
    if (data?.tenant) setLastTenant(data.tenant);
  }, [data?.tenant]);
  const tenant = data?.tenant ?? (lastTenant?.key === tenantKey ? lastTenant : null);
  const busy = state.status === "loading";
  const oauthReturn = useOAuthReturn({ actorId, tenantKey, ready: state.status === "ready", inventory: data, canManageMcps, onRestore: setMcpDialog, onAuthorizationRedirect, fetchImpl, onSessionExpired });
  const categoriesList = [...localCategories, ...(tenantKey === null ? [] : categories)];
  const label = category === "search" ? "Search results" : categoriesList.find(item => item.id === category)?.name ?? "MCP integrations";

  const sectionName = data?.status === "unavailable" && category !== "ai" && category !== "search" ? "Available integrations" : label;
  const items = category === "ai" || category === "search"
    ? data?.items.slice().sort((a, b) => a.name.localeCompare(b.name))
    : data?.items;

  useEffect(() => setSearchInput(search), [search]);
  useEffect(() => {
    if (searchInput === search) return;
    const timer = window.setTimeout(() => {
      const query = new URLSearchParams();
      if (searchInput.trim()) query.set("q", searchInput);
      navigate(`${base}/${searchInput.trim() ? "search" : "connected"}${query.size ? `?${query}` : ""}`, { replace: true });
    }, 350);
    return () => window.clearTimeout(timer);
  }, [searchInput, search, base, navigate]);
  function selectCategory(value: string) { setSearchInput(""); navigate(`${base}/${value}`); }
  function selectCursor(value: string | null) {
    const next = new URLSearchParams(location.search);
    if (value) next.set("cursor", value); else next.delete("cursor");
    navigate(`${base}/${category}${next.size ? `?${next}` : ""}`);
  }

  function closeMcp() { setMcpDialog(null); setRetry(value => value + 1); }
  function canEditConnection(connection: IntegrationConnection) {
    return (canEditApplications && connection.provider === "telnyx" && connection.name === "telnyx") ||
      (canEdit && (connection.canEdit || (tenantKey !== null && connection.source === "platform")));
  }
  function openMcp(connection: McpConnection) { if (canManageMcps || connection.status !== "revoked") setMcpDialog({ tenantKey, actorId, connection }); }
  const showMcpDialog = !!mcpDialog && mcpDialog.tenantKey === tenantKey && mcpDialog.actorId === actorId && (!!mcpDialog.connection || canManageMcps);

  const rows = items?.map((item): DirectoryRow => {
    const { provider, listing, endpointSetup } = item;
    const connect = provider ? () => onManage(provider, undefined)
      : tenantKey && (listing || endpointSetup) && canManageMcps ? () => setMcpDialog({ tenantKey, actorId, listing, endpointSetup }) : undefined;
    return {
      id: item.id, name: item.name, provider, capabilities: item.capabilities, summary: item.summary, logoUrl: item.logoUrl,
      connect: item.canConnect && (item.kind !== "mcp" || (canManageMcps && csrfToken && (listing || endpointSetup))) ? connect : undefined,
      removing: removingProvider === provider,
      connections: item.connections.map(connection => ({
        name: connection.name, connected: connection.status === "connected",
        edit: provider && canEditConnection(connection) ? () => onManage(provider, connection) : undefined,
        remove: provider && onRemove && connection.canEdit && connection.credentialId &&
          (tenantKey === null || connection.source === "tenant") ? () => onRemove(provider, connection.name) : undefined,
      })),
      mcpConnections: item.mcpConnections.map(connection => {
        const inherited = tenantKey !== null && connection.ownerScope === "platform";
        const editable = connection.canEdit && canManageMcps;
        const inheritedReadOnly = inherited && !editable;
        return {
          id: connection.id, serverName: connection.serverName, connected: connection.status === "connected",
          inherited, inheritedReadOnly,
          open: () => setMcpDialog({ tenantKey, actorId, connection: { ...connection, canEdit: editable } }),
          connectTenant: inheritedReadOnly && canManageMcps && csrfToken
            ? () => setMcpDialog({ tenantKey, actorId, tenantAccountEndpoint: connection.endpoint }) : undefined,
        };
      }),
    };
  });

  return <>
    {showMcpDialog && mcpDialog && <McpSetupDialog setup={mcpDialog.endpointSetup} key={`${tenantKey}:${mcpDialog.connection?.id ?? mcpDialog.listing?.reference.integration_id ?? "new"}`} tenantKey={tenantKey} tenantName={data?.tenant?.name} csrfToken={csrfToken} fetchImpl={fetchImpl} onSessionExpired={onSessionExpired} onClose={closeMcp} onConnected={closeMcp} onOpenConnection={openMcp} allowTenantOverride={canManageMcps && tenantKey !== null} connection={mcpDialog.connection ? { ...mcpDialog.connection, canEdit: mcpDialog.connection.canEdit && canManageMcps } : undefined} listing={mcpDialog.listing} tenantAccountEndpoint={mcpDialog.tenantAccountEndpoint} initialDraft={mcpDialog.initialDraft} returnTo={oauthReturn.returnTo} onAuthorize={oauthReturn.authorize} recoveryNotice={mcpDialog.initialDraft ? oauthReturn.notice ?? undefined : undefined} />}
    <OAuthRecoveryNotice notice={showMcpDialog && mcpDialog?.initialDraft ? null : oauthReturn.notice}
      onRetry={oauthReturn.retryRecovery} />
    <DirectoryFrame tenant={tenant}
      title={tenantKey === null ? "Platform Integrations" : "Integrations"}
      label={label} base={base} category={category} categoriesList={categoriesList}
      loadingCategories={loadingCategories} categoriesFailed={categoriesFailed}
      refreshCategories={tenantKey ? refreshCategories : undefined} selectCategory={selectCategory}
      searchInput={searchInput} onSearch={setSearchInput} busy={busy}
      retryDirectory={data?.status === "unavailable" ? () => setRetry(value => value + 1) : undefined}
      connectSip={sip.connect}
      connectMcp={canManageMcps && csrfToken ? () => setMcpDialog({ tenantKey, actorId }) : undefined}
    >
        {sip.dialog && <EditorTheme><AccountForm key={tenantKey + ":" + sip.dialog.account?.id} {...sip.dialog} /></EditorTheme>}
        {sip.rows && <SipAccountRows {...sip.rows} />}
        <DirectoryResults items={rows} sectionName={sectionName} status={state.status}
          connected={category === "connected"} pagination={data?.pagination} selectCursor={selectCursor}
          onRetry={() => setRetry(value => value + 1)} hasSipRows={!!sip.rows} removing={!!removingProvider} />
    </DirectoryFrame>
  </>;
}
