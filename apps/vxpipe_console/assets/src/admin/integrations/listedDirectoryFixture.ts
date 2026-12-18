import { modelCatalogFixture } from "../modelCatalogFixtures";
import { listedMethod, type McpDirectoryEntry } from "./listedMcp";

export function listedDirectoryFixture(entry: McpDirectoryEntry, connected: boolean, readOnly: boolean, outage: boolean) {
  const tenant = { key: "fixture", name: "Fixture" };
  let saved = connected;
  let generation = 1;
  const recipe = entry.authentication;
  const reference = { directory_id: entry.directory_id, integration_id: entry.integration_id, entry_revision: entry.revision,
    page: { scope: "tenant", category: "calendar", limit: 20 } };
  const record = () => ({ id: "fixture-listed", tenant_key: "fixture", endpoint: entry.endpoint, server_name: entry.name,
    auth_method: recipe.type === "oauth2" ? "oauth" : listedMethod(entry), generation, status: "connected", tool_count: 2, can_edit: !readOnly,
    directory_id: `${entry.directory_id}/${entry.integration_id}`, directory_entry: entry });
  return async (input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input);
    const url = new URL(path, "https://console.example.test");
    if (url.pathname.endsWith("/sip-accounts")) return init?.method === "POST"
      ? Response.json({ error: { code: "sip_server_not_allowed" } }, { status: 422 })
      : Response.json({ accounts: [] });
    if (url.pathname.endsWith("/telnyx-connection") && !init?.method) return Response.json({
      tenant, platform_application_id: null, credential: null, applications: [],
      webhook_urls: { platform: "https://calls.example.test/webhooks/platform/telnyx",
        tenant: "https://calls.example.test/webhooks/tenants/fixture/telnyx" },
    });
    if (url.pathname.includes("/service-bindings/") && !init?.method) return Response.json({ tenant, bindings: [], model_catalog: modelCatalogFixture,
      provider_capabilities: { google: ["credential", "llm"], telnyx: ["credential", "telephony"] } });
    const body = init?.body ? JSON.parse(String(init.body)) : {};
    if (path.endsWith("/mcp-discovery")) return Response.json({ discovery: { ...body, outcome: "anonymous", suggested_method: "none", server_name: "Fixture tools" } });
    if (init?.method && init.method !== "GET" && !url.pathname.includes("/mcp-connections")) return Response.json({}, { status: 422 });
    if (init?.method === "POST" && !body.listing) return Response.json({}, { status: 422 });
    if (init?.method === "POST") { saved = true; return Response.json({ connection: record() }, { status: 201 }); }
    if (init?.method === "PATCH") { if (!body.refresh_tools) generation++; return Response.json({ connection: record() }); }
    if (init?.method === "DELETE") { saved = false; generation++; return Response.json({ connection: { ...record(), status: "revoked" } }); }
    if (path.endsWith("/mcp-connections/fixture-listed")) return Response.json({ connection: { ...record(),
      ...(recipe.type === "oauth2" ? { oauth: { registration_method: "dcr", grant_type: "authorization_code", auth_method: "none" } } : {}),
      tools: [{ name: "list_events" }, { name: "create_event" }] } });
    if (path.endsWith("/categories")) return outage ? new Response(null, { status: 503 }) : Response.json({ categories: [{ id: "calendar", name: "Calendar", integration_count: 1 }] });
    const row = { id: "calendar", revision: 1, name: entry.name, kind: "mcp", summary: "Find and manage calendar events.",
      listing: reference, connection: { endpoint: entry.endpoint, authentication: recipe }, connections: [], mcp_connections: saved ? [record()] : [], can_connect: !saved && !readOnly,
      setup_notes: entry.setup_notes, setup_url: entry.setup_url, documentation_url: entry.documentation_url };
    const category = url.searchParams.get("category");
    const search = url.searchParams.get("q")?.trim().toLowerCase();
    const providers = [
      { category: "ai", provider: "google", name: "Google AI Studio", capabilities: ["llm"] },
      { category: "telephony", provider: "telnyx", name: "Telnyx", capabilities: ["telephony"] },
    ].filter(item => search ? item.name.toLowerCase().includes(search) : item.category === category)
      .map(({ provider, name, capabilities }) => ({ id: "provider-" + provider, kind: "provider", name, capabilities,
        connection: { provider_id: provider }, connections: [], can_connect: !readOnly }));
    const includeCalendar = search ? entry.name.toLowerCase().includes(search) && (!outage || saved)
      : category === "connected" ? saved : category === "calendar" && !outage;
    const items = includeCalendar ? [row, ...providers] : providers;
    const local = category === "connected";
    return Response.json({ tenant, installation_version: "0.1.0", connections: [], mcp_connections: saved ? [record()] : [],
      directory_status: local ? "local" : outage ? "unavailable" : "available",
      fallback_items: !local && outage ? items : [], local_items: local ? items : [],
      page: local || outage ? null : { items, pagination: { total_items: items.length, start_index: items.length ? 1 : 0, end_index: items.length, next_cursor: null, previous_cursor: null } } });
  };
}
