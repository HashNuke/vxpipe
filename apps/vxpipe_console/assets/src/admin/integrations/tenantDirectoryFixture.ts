import { sampleAccountResponse, type SampleAccount } from "../sipStories/sampleAccounts";
import { modelCatalogFixture } from "../modelCatalogFixtures";

export const fixtureTenant = { key: "fixture", name: "Fixture" };

type Connection = {
  id: string; server_name: string; endpoint: string; status: string;
};

export function tenantDirectoryFixture({ inherited = false, readOnly = false, inventoryDelay = 0, outage = false, platform = false } = {}) {
  const tenant = fixtureTenant;
  let accounts: SampleAccount[] = [];
  let refreshed = false;
  const bindings = inherited ? [{ provider: "google", name: "google", source: "platform", status: "connected",
    credential_id: "fixture-platform-google", platform_available: true, saved_fields: ["api_key"], last_validated_at: null, can_edit: false }] : [];
  return async (input: RequestInfo | URL, init?: RequestInit, connections: Connection[] = []) => {
    const url = new URL(String(input), "https://console.example.test");
    const path = url.pathname;
    const sip = "/api/tenants/" + tenant.key + "/sip-accounts";
    if (path === sip || path.startsWith(sip + "/")) {
      return sampleAccountResponse(path.slice(sip.length + 1), accounts, init, readOnly ? undefined : rows => { accounts = rows; });
    }
    if (init?.method && init.method !== "GET") return Response.json({}, { status: 422 });
    if (path.endsWith("/telnyx-connection")) return Response.json({
      tenant: platform ? null : tenant, platform_application_id: null, credential: null, applications: [],
      webhook_urls: { platform: "https://calls.example.test/webhooks/platform/telnyx",
        tenant: platform ? null : "https://calls.example.test/webhooks/tenants/fixture/telnyx" },
    });
    if (path.endsWith("/categories")) {
      if (new Headers(init?.headers).get("x-directory-mode") === "refresh") {
        await new Promise(resolve => setTimeout(resolve, inventoryDelay));
        refreshed = true;
      }
      return Response.json({ categories: refreshed ? [{ id: "calendar", name: "Calendar", integration_count: 0 }] : [] });
    }
    if (!path.endsWith("/integrations")) return Response.json({ tenant: platform ? null : tenant, bindings, model_catalog: modelCatalogFixture,
      provider_capabilities: { google: ["credential", "llm"], telnyx: ["credential", "telephony"] } });
    if (inventoryDelay) await new Promise(resolve => setTimeout(resolve, inventoryDelay));
    const category = url.searchParams.get("category");
    const search = url.searchParams.get("q")?.trim().toLowerCase();
    const fallback = outage && !search && !["connected", "ai", "telephony"].includes(category ?? "");
    const providers = [
      { category: "ai", provider: "google", name: "Google AI Studio", capabilities: ["llm"], connections: bindings },
      { category: "telephony", provider: "telnyx", name: "Telnyx", capabilities: ["telephony"], connections: [] },
    ].filter(item => fallback || (search ? item.name.toLowerCase().includes(search)
      : category === "connected" ? item.connections.length : item.category === category))
      .map(({ provider, name, capabilities, connections }) => ({ id: "provider-" + provider, kind: "provider", name, capabilities,
        connection: { provider_id: provider }, connections, can_connect: !readOnly && !connections.length }));
    const tools = connections.filter(item => item.status === "connected" &&
      (fallback || (search ? item.server_name.toLowerCase().includes(search) : category === "connected")))
      .map(item => ({ id: "mcp-" + item.id, kind: "mcp", name: item.server_name, connection: { endpoint: item.endpoint },
        connections: [], mcp_connections: [item], can_connect: false }));
    const local = category === "connected";
    const items = [...providers, ...tools];
    return Response.json({ tenant: platform ? null : tenant, installation_version: "0.1.0", directory_status: local ? "local" : outage ? "unavailable" : "available", connections: bindings,
      mcp_connections: connections, fallback_items: !local && outage ? items : [], local_items: local ? items : [],
      page: local || outage ? null : { items, pagination: { total_items: items.length, start_index: items.length ? 1 : 0,
        end_index: items.length, next_cursor: null, previous_cursor: null } } });
  };
}
