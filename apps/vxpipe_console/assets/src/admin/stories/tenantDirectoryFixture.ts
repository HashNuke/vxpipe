import { setupProviders, type SetupTenant } from "../setupCatalog";
import { sampleAccountResponse, type SampleAccount } from "../sipStories/sampleAccounts";
import { modelCatalogFixture } from "../modelCatalogFixtures";

export const fixtureTenant = { key: "fixture", name: "Fixture" };

type Connection = {
  id: string; server_name: string; endpoint: string; status: string;
};

type Native = { invalid?: boolean; provider: string; name?: string; inherited?: boolean };
type Options = {
  telnyx?: { shared: boolean; application: boolean; aiOnly: boolean; savedSip: boolean };
  canManage?: boolean; tenant?: SetupTenant; inherited?: boolean; readOnly?: boolean; inventoryDelay?: number;
  connected?: boolean; outageOnce?: boolean; outage?: boolean; platform?: boolean; services?: Native[]; providers?: string[];
};

export function tenantDirectoryFixture({ tenant = fixtureTenant, inherited = false, readOnly = false, canManage = !readOnly, inventoryDelay = 0,
  telnyx, outage: offline = false, outageOnce = false, connected = false, platform = false, services = [], providers = ["google", "telnyx"] }: Options = {}) {
  let generation = 1;
  let endpoint = "https://mcp.example.test/mcp";
  let method = "none";
  const saved = () => ({ id: "fixture-mcp", tenant_key: platform ? null : tenant.key, owner_scope: platform ? "platform" : "tenant",
    server_name: "Fixture tools", endpoint, auth_method: method, generation, status: "connected", tool_count: 2, can_edit: canManage });
  let platformId = telnyx?.shared || (platform && services.some(row => row.provider === "telnyx")) ? "2912345678901234567" : null;
  let applicationId: string | null = telnyx?.application ? "demo-application" : null;
  let logins = telnyx?.savedSip ? [
    { id: "11111111-1234-4321-8000-000000000000", username: "demoSupport", flows: 2 },
    { id: "11111111-1234-4321-8000-000000000001", username: "demoSales", flows: 0 },
  ] : [];
  let accounts: SampleAccount[] = [];
  let refreshed = false;
  const available = setupProviders.filter(provider => providers.includes(provider.id)).map(provider => ({
    provider: provider.id, name: provider.name, category: provider.capabilities.includes("telephony") ? "telephony" : "ai",
    capabilities: provider.capabilities.map(item => item === "s2s" ? "sts" : item),
  }));
  const capabilities = Object.fromEntries(available.map(item => [item.provider, ["credential", ...item.capabilities]]));
  function binding({ provider, name = provider, inherited = false }: Native) {
    return { provider, name, source: inherited || platform ? "platform" : "tenant", status: "connected",
      credential_id: inherited ? null : ("fixture-" + provider + "-" + name).slice(0, 128), platform_available: inherited || platform || (provider === "telnyx" && !!platformId),
      saved_fields: inherited ? [] : provider === "twilio" ? ["account_sid", "auth_token"]
        : provider === "telnyx" && !telnyx?.aiOnly ? ["api_key", "public_key"] : ["api_key"], last_validated_at: null, can_edit: !readOnly && !inherited };
  }
  const defaults = services.filter(row => row.inherited).map(binding);
  let bindings = (inherited ? [...services, { provider: "google", inherited }] : services)
    .filter(row => available.some(provider => provider.provider === row.provider)).map((row: Native) =>
      row.invalid ? { ...binding({ ...row, inherited: false }), platform_available: true, status: "invalid" } : binding(row));
  return async (input: RequestInfo | URL, init?: RequestInit, connections: Connection[] = []) => {
    const url = new URL(String(input), "https://console.example.test");
    const path = url.pathname;
    if (path.endsWith("/mcp-discovery")) return Response.json({ discovery: {
      ...JSON.parse(String(init?.body)), outcome: "anonymous", suggested_method: "none", server_name: "Fixture tools",
    } });
    if (path.includes("/mcp-connections")) {
      if (!init?.method) return Response.json({ connection: { ...saved(), tools: [{ name: "list_events" }, { name: "create_event" }] } });
      if (!canManage) return new Response(null, { status: 403 });
      const body = init.body ? JSON.parse(String(init.body)) : {};
      if (body.endpoint) endpoint = body.endpoint;
      if (body.auth_method) method = body.auth_method;
      connected = init.method !== "DELETE";
      if (!body.refresh_tools) generation++;
      return Response.json({ connection: { ...saved(), status: connected ? "connected" : "revoked" } }, { status: init.method === "POST" ? 201 : 200 });
    }
    const sip = "/api/tenants/" + tenant.key + "/sip-accounts";
    if (path === sip || path.startsWith(sip + "/")) {
      return sampleAccountResponse(path.slice(sip.length + 1), accounts, init, readOnly ? undefined : rows => { accounts = rows; });
    }
    if (path.includes("/credentials") && init?.method && !readOnly) {
      if (path.endsWith("/test")) return Response.json({ status: "valid" });
      if (init.method === "DELETE") {
        const removed = bindings.find(row => row.credential_id === path.split("/").pop());
        bindings = bindings.filter(row => row !== removed);
        const fallback = defaults.find(row => row.provider === removed?.provider && row.name === removed.name);
        if (fallback) bindings.push(fallback);
      } else {
        const { provider, name } = JSON.parse(String(init.body));
        const next = binding({ provider, name });
        if (defaults.some(row => row.provider === provider && row.name === next.name)) next.platform_available = true;
        bindings = [...bindings.filter(row => row.provider !== provider || row.name !== next.name), next];
      }
      return Response.json({});
    }
    if (path.endsWith("/telnyx-connection")) {
      if (init?.method === "PATCH") {
        const changes = JSON.parse(String(init.body));
        if (changes.sip_credentials && !readOnly) {
          const { id = crypto.randomUUID(), username, remove } = changes.sip_credentials;
          const previous = logins.find(login => login.id === id);
          logins = logins.filter(login => login.id !== id);
          if (!remove) logins.push({ id, username, flows: previous?.flows ?? 0 });
        }
        if ("application_id" in changes && canManage) {
          if (platform) platformId = changes.application_id;
          else applicationId = changes.application_id;
        }
        if ("credentials" in changes && !readOnly) {
          bindings = bindings.filter(row => row.provider !== "telnyx" || row.name !== "telnyx");
          if (changes.credentials) bindings.push(binding({ provider: "telnyx" }));
        }
      }
      return Response.json({
        tenant: platform ? null : tenant, platform_application_id: platformId, sip_credentials: logins,
        credential: bindings.find(row => row.provider === "telnyx" && row.name === "telnyx") ?? null,
        applications: !platform && applicationId ? [{ id: "5eef6e68-11aa-434a-9a99-abc123def456", name: "support",
          provider_connection_id: applicationId, outbound_number: null, published_routes: [] }] : [],
        webhook_urls: { platform: "https://calls.example.test/webhooks/platform/telnyx",
          tenant: platform ? null : `https://calls.example.test/webhooks/tenants/${tenant.key}/telnyx` },
      });
    }
    if (init?.method && init.method !== "GET") return Response.json({}, { status: 422 });
    if (path.endsWith("/categories")) {
      if (new Headers(init?.headers).get("x-directory-mode") === "refresh") {
        await new Promise(resolve => setTimeout(resolve, inventoryDelay));
        refreshed = true;
      }
      return Response.json({ categories: refreshed ? [{ id: "calendar", name: "Calendar", integration_count: 0 }] : [] });
    }
    if (!path.endsWith("/integrations")) return Response.json({ tenant: platform ? null : tenant, bindings, model_catalog: modelCatalogFixture,
      provider_capabilities: capabilities });
    if (inventoryDelay) await new Promise(resolve => setTimeout(resolve, inventoryDelay));
    const category = url.searchParams.get("category");
    const search = url.searchParams.get("q")?.trim().toLowerCase();
    if (connected) connections = [...connections, saved()];
    const outage = offline || outageOnce;
    outageOnce = false;
    const fallback = outage && !search && !["connected", "ai", "telephony"].includes(category ?? "");
    const rows = available.map(item => ({ ...item, connections: bindings.filter(row => row.provider === item.provider) }))
      .filter(item => fallback || (search ? item.name.toLowerCase().includes(search)
      : category === "connected" ? item.connections.length : item.category === category))
      .map(({ provider, name, capabilities, connections }) => ({ id: "provider-" + provider, kind: "provider", name, capabilities,
        connection: { provider_id: provider }, connections, can_connect: !readOnly && !connections.length }));
    const tools = connections.filter(item => item.status === "connected" &&
      (fallback || (search ? item.server_name.toLowerCase().includes(search) : category === "connected")))
      .map(item => ({ id: "mcp-" + item.id, kind: "mcp", name: item.server_name, connection: { endpoint: item.endpoint },
        connections: [], mcp_connections: [item], can_connect: false }));
    const local = category === "connected";
    const items = [...rows, ...tools];
    return Response.json({ tenant: platform ? null : tenant, installation_version: "0.1.0", directory_status: local ? "local" : outage ? "unavailable" : "available", connections: bindings,
      mcp_connections: connections, fallback_items: !local && outage ? items : [], local_items: local ? items : [],
      page: local || outage ? null : { items, pagination: { total_items: items.length, start_index: items.length ? 1 : 0,
        end_index: items.length, next_cursor: null, previous_cursor: null } } });
  };
}
