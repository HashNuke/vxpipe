import { connectionMetadata } from "../connectionMetadata";
import { setupProviders, type SetupProviderId, type SetupProvider, type SetupConnection } from "../setupCatalog";
import { parseEndpointSetup, type EndpointSetup, listedMethod, parseDirectoryEntry, parseListing, type McpDirectoryEntry, type McpListing } from "./listedMcp";

export type IntegrationConnection = SetupConnection & {
  provider: SetupProviderId; name: string; source: "tenant" | "platform";
  status: "connected" | "invalid" | "unavailable"; credentialId: string | null; canEdit: boolean;
};
export type McpConnection = {
  id: string; endpoint: string; serverName: string; authMethod: string; generation: number;
  status: "connected" | "reconnect_required" | "revoked"; toolCount: number; canEdit: boolean;
  ownerScope?: "platform" | "tenant"; directoryEntry?: McpDirectoryEntry;
};
export type IntegrationEntry = {
  id: string; name: string; kind: "provider" | "mcp"; summary: string;
  provider?: SetupProviderId; capabilities: SetupProvider["capabilities"]; logoUrl?: string; mcpConnections: McpConnection[]; connections: IntegrationConnection[]; canConnect: boolean;
  listing?: McpListing; endpointSetup?: EndpointSetup;
};
export type IntegrationPagination = {
  total: number; start: number; end: number; next: string | null; previous: string | null;
};
export type IntegrationInventory = {
  tenant: { key: string; name: string } | null; version: string;
  status: "local" | "available" | "unavailable"; items: IntegrationEntry[];
  mcpConnections: McpConnection[]; connections: IntegrationConnection[]; pagination: IntegrationPagination | null;
};
export type IntegrationCategory = { id: string; name: string; count: number };

const object = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);
const invalid = () => new Error("Integration inventory is unavailable. Retry to load current connections.");
const text = (value: unknown, max = 2048): value is string => typeof value === "string" && value.length <= max;
const integer = (value: unknown): value is number => Number.isSafeInteger(value) && Number(value) >= 0;
const cursor = (value: unknown): value is string | null => value === null || (text(value) && value.length > 0);
const provider = (value: unknown): value is SetupProviderId => setupProviders.some(item => item.id === value);

function connection(value: unknown): IntegrationConnection {
  if (!object(value) || !provider(value.provider) || !text(value.name, 128) ||
    !["tenant", "platform"].includes(String(value.source)) ||
    !["connected", "invalid", "unavailable"].includes(String(value.status)) ||
    !(value.credential_id === null || text(value.credential_id, 128)) || typeof value.can_edit !== "boolean") throw invalid();
  return { ...connectionMetadata(value, invalid), provider: value.provider, name: value.name, source: value.source as IntegrationConnection["source"],
    status: value.status as IntegrationConnection["status"], credentialId: value.credential_id as string | null, canEdit: value.can_edit };
}

export function parseMcpConnection(value: unknown, tenantKey: string | null, allowRevoked = false): McpConnection {
  if (!object(value)) throw invalid();
  const platform = value.owner_scope === "platform";
  if ((platform
      ? (value.tenant_key !== null && value.tenant_key !== "platform") || (tenantKey !== null && value.can_edit !== false)
      : tenantKey === null || value.tenant_key !== tenantKey || (value.owner_scope !== undefined && value.owner_scope !== "tenant")) ||
    !text(value.id, 128) || !value.id || !text(value.endpoint) || !value.endpoint.startsWith("https://") ||
    !text(value.server_name, 200) || !text(value.auth_method, 32) ||
    !integer(value.generation) || value.generation < 1 || !integer(value.tool_count) ||
    !["connected", "reconnect_required", ...(allowRevoked ? ["revoked"] : [])].includes(String(value.status)) || typeof value.can_edit !== "boolean") throw invalid();
  const directoryEntry = value.directory_entry == null ? undefined : parseDirectoryEntry(value.directory_entry);
  if (directoryEntry && (value.directory_id !== `${directoryEntry.directory_id}/${directoryEntry.integration_id}` ||
    value.endpoint !== directoryEntry.endpoint || value.server_name !== directoryEntry.name ||
    value.auth_method !== (directoryEntry.authentication.type === "oauth2" ? "oauth" : listedMethod(directoryEntry)))) throw invalid();
  return { id: value.id, endpoint: value.endpoint, serverName: value.server_name, authMethod: value.auth_method, directoryEntry,
    ownerScope: platform ? "platform" : "tenant",
    generation: value.generation, status: value.status as McpConnection["status"], toolCount: value.tool_count, canEdit: value.can_edit };
}

function storedLogo(value: Record<string, unknown>) {
  const { asset_key: key, asset_format: format } = value;
  if (typeof key !== "string" || key !== value.id || !/^[a-z][a-z0-9-]{0,63}$/.test(key) ||
    typeof format !== "string" || !["png", "jpg", "ico", "gif", "svg", "webp"].includes(format)) return undefined;
  return `https://storage.vxpipe.com/icons/${key}/logo.${format}`;
}

function entry(value: unknown, tenantKey: string | null): IntegrationEntry {
  if (!object(value) || !text(value.id, 128) || !text(value.name, 200) || !["provider", "mcp"].includes(String(value.kind)) ||
    !Array.isArray(value.connections) || typeof value.can_connect !== "boolean" || !object(value.connection)) throw invalid();
  if (value.kind === "provider" && !provider(value.connection.provider_id)) throw invalid();
  const capabilities = value.kind === "provider" ? value.capabilities ?? [] : [];
  if (!Array.isArray(capabilities) || capabilities.length > 6 ||
    !capabilities.every(item => ["stt", "llm", "tts", "sts", "telephony", "decisions"].includes(item))) throw invalid();
  const mcps = value.mcp_connections ?? (value.kind === "provider" ? [] : undefined);
  if (!Array.isArray(mcps)) throw invalid();
  const mcpConnections = mcps.map(item => parseMcpConnection(item, tenantKey));
  const occupied = new Set(mcpConnections.filter(item => item.ownerScope === "tenant").map(item => item.endpoint));
  const endpointSetup = value.kind === "mcp" ? parseEndpointSetup(value, occupied) : undefined;
  return { endpointSetup, id: value.id, name: value.name, mcpConnections, kind: value.kind as IntegrationEntry["kind"],
    provider: value.kind === "provider" ? value.connection.provider_id as SetupProviderId : undefined,
    capabilities: capabilities.map(value => value === "sts" ? "s2s" : value) as SetupProvider["capabilities"],
    summary: text(value.summary, 200) ? value.summary : "",
    logoUrl: storedLogo(value),
    connections: value.connections.map(connection), canConnect: value.can_connect,
    listing: !endpointSetup && value.kind === "mcp" ? parseListing(value) : undefined };
}

export function parseInventory(value: unknown, tenantKey: string | null): IntegrationInventory {
  if (!object(value) || !Array.isArray(value.connections) || value.connections.length > 1500 ||
    !text(value.installation_version, 128) || !["local", "available", "unavailable"].includes(String(value.directory_status))) throw invalid();
  const tenant = value.tenant;
  if (tenantKey === null ? tenant !== null : !object(tenant) || tenant.key !== tenantKey || !text(tenant.name, 200)) throw invalid();
  let pagination: IntegrationPagination | null = null;
  let items: unknown;
  if (value.directory_status === "available") {
    if (!object(value.page) || !object(value.page.pagination)) throw invalid();
    const page = value.page.pagination;
    if (![page.total_items, page.start_index, page.end_index].every(integer) || !cursor(page.next_cursor) || !cursor(page.previous_cursor)) throw invalid();
    pagination = { total: page.total_items as number, start: page.start_index as number, end: page.end_index as number, next: page.next_cursor, previous: page.previous_cursor };
    items = value.page.items;
  } else {
    items = value.directory_status === "local" ? value.local_items : value.fallback_items;
  }
  if (!Array.isArray(items) || items.length > 1500) throw invalid();
  const parsed = items.map(item => entry(item, tenantKey));
  const installed = value.directory_status === "available" ? value.local_items ?? [] : [];
  if (!Array.isArray(installed) || installed.length > setupProviders.length) throw invalid();
  const installedItems = installed.map(item => entry(item, tenantKey));
  if (installedItems.some(item => !item.provider || parsed.some(remote => remote.provider === item.provider))) throw invalid();
  if (pagination) {
    const extra = value.local_item_count ?? installedItems.length;
    if (!integer(extra) || extra < installedItems.length || extra > setupProviders.length) throw invalid();
    pagination = { ...pagination,
      start: pagination.previous ? pagination.start + extra : (pagination.total + extra > 0 ? 1 : 0),
      end: pagination.end + extra,
      total: pagination.total + extra,
    };
  }
  const mcps = value.mcp_connections ?? (parsed.every(item => item.kind === "provider") ? [] : undefined);
  if (!Array.isArray(mcps) || mcps.length > 1500) throw invalid();
  const mcpConnections = mcps.map(item => parseMcpConnection(item, tenantKey));
  if (new Set(mcpConnections.map(item => item.id)).size !== mcpConnections.length) throw invalid();
  const visible = [...parsed, ...installedItems];
  if (new Set(visible.map(item => item.id)).size !== visible.length) throw invalid();
  return { tenant: tenant as IntegrationInventory["tenant"], version: value.installation_version,
    status: value.directory_status as IntegrationInventory["status"], items: visible,
    connections: value.connections.map(connection), mcpConnections, pagination };
}

export function integrationQuery(category: string, search: string, pageCursor: string | null) {
  const params = new URLSearchParams();
  const query = search.trim();
  if (query) params.set("q", query); else params.set("category", category);
  if (pageCursor && category !== "connected") params.set("cursor", pageCursor);
  return params.toString();
}

export function parseCategories(value: unknown): IntegrationCategory[] {
  if (!object(value) || !Array.isArray(value.categories) || value.categories.length > 1000) throw invalid();
  return value.categories.map(item => {
    if (!object(item) || !text(item.id, 64) || !text(item.name, 64) || !integer(item.integration_count)) throw invalid();
    return { id: item.id, name: item.name, count: item.integration_count };
  });
}
