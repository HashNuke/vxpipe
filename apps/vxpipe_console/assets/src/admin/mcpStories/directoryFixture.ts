import { pendingResponse } from "../stories/pendingResponse";
import { tenantDirectoryFixture } from "../stories/tenantDirectoryFixture";
import { parseListing, type McpDirectoryEntry } from "../integrations/listedMcp";
import { storySetupProviders } from "../stories/morseProviderFixture";
import { expandedRemoteCatalog, remoteCatalog } from "./remoteDirectory";
import type { Scenario } from "./fixtures";

export function initialCategory(scenario: Scenario) {
  const preset = remoteCatalog.integrations.find(item => item.id === scenario);
  if (preset) return "/" + preset.category_ids[0];
  if (scenario === "directory-search-versions") return "?q=Google";
  if (scenario === "directory-expanded") return "/knowledge";
  if (["directory-crm", "directory-office"].includes(scenario)) return "/" + scenario.slice(10);
  if (["directory-telephony", "connect-telnyx", "connect-twilio"].includes(scenario)) return "/telephony";
  if (["directory-ai", "connect-google", "connect-deepgram", "picker", "already-connected-ai"].includes(scenario)) return "/ai";
  if (scenario.startsWith("directory-") && !scenario.startsWith("directory-connections") && scenario !== "directory-reconnect") return "/calendar";
  return "";
}

export function directoryFixture(scenario: Scenario, canEditCredentials: boolean) {
  const catalog = scenario === "directory-expanded" ? expandedRemoteCatalog : remoteCatalog;
  const readOnly = scenario === "read-only";
  const reconnect = scenario === "reconnect" || scenario === "directory-reconnect";
  const directory = tenantDirectoryFixture({ readOnly: readOnly || !canEditCredentials, canManage: !readOnly, providers: storySetupProviders().map(row => row.id),
    services: ["empty", "services", "connected", "already-connected-ai", "directory-unavailable", "read-only"].includes(scenario) ? [{ provider: "google" }] : [],
    outageOnce: scenario === "directory-unavailable" });
  const saved = reconnect || ["directory-expanded", "services", "connected", "already-connected-mcp", "connected-no-tools", "directory-connections-error",
    "directory-connections-loading", "directory-unavailable", "read-only"].includes(scenario);
  const office = { id: "office", tenant_key: "fixture", server_name: "Office tools", endpoint: "https://office.example.test/mcp",
    auth_method: "none", generation: 1, status: reconnect ? "reconnect_required" : "connected",
    tool_count: scenario === "connected-no-tools" ? 0 : 2, can_edit: !readOnly };
  type RecordRow = typeof office & { oauth?: { registration_method: string; grant_type: string; auth_method: string }; directory_id?: string; directory_entry?: McpDirectoryEntry };
  const records = new Map<string, RecordRow>();
  if (saved) records.set(office.id, office);
  let nextId = 0;
  let categoriesFailed = scenario === "directory-unavailable";
  let connectionFailed = scenario === "connection-error";
  let first = true;
  let pageError = scenario === "directory-page-error";
  let discoveryFailed = scenario === "discovery-failed";
  let provisional: RecordRow | undefined;
  const request = async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), "https://console.example.test");
    const path = url.pathname;
    const body = init?.body ? JSON.parse(String(init.body)) : {};
    if (path.endsWith("/categories")) {
      if (categoriesFailed) { categoriesFailed = false; return new Response(null, { status: 503 }); }
      return Response.json({ categories: catalog.categories });
    }
    const item = catalog.integrations.find(row => row.id === body.listing?.integration_id);
    const known = records.get(body.connection_id);
    const listing = item ? parseListing({ ...item, listing: body.listing })?.entry : known?.directory_entry;
    if (path.endsWith("/mcp-discovery")) {
      if (discoveryFailed) { discoveryFailed = false; return new Response(null, { status: 503 }); }
      const auth = listing?.authentication;
      if (known?.oauth || auth?.type === "oauth2" || ["cimd","dcr","custom-oauth","registration-required","authorizing","installation-url-required"].includes(scenario)) {
        const method = known?.oauth?.registration_method ?? (auth?.type === "oauth2" ? auth.registration : scenario);
        const issuer = "https://auth.example.test";
        return Response.json({ discovery: { endpoint: listing?.endpoint ?? known?.endpoint ?? body.endpoint, listing, revision: body.revision,
          ...(known?.oauth ? { connection_id: known.id, generation: known.generation,
            oauth_registration: { method, reusable: method === "dcr" } } : {}),
          outcome: "oauth", suggested_method: method === "dcr" ? "dcr" : ["preregistered","custom-oauth","registration-required"].includes(method) ? "own_client" : "cimd",
          supported_grants: ["authorization_code"], issuers: [issuer], resource: { resource: listing?.endpoint ?? known?.endpoint ?? body.endpoint },
          oauth_client: scenario === "installation-url-required" ? undefined : { callback_url: "https://console.example.test/oauth/mcp/callback", client_id: "https://console.example.test/oauth/client-metadata.json" },
          oauth: { issuer, authorization_endpoint: issuer + "/authorize", token_endpoint: issuer + "/token",
            registration_endpoint: issuer + "/register", client_id_metadata_document_supported: true,
            token_endpoint_auth_methods_supported: ["none", "client_secret_basic"] } } });
      }
    }
    const oauth = /\/(mcp-)?oauth$/.test(path);
    if (oauth || path.includes("/mcp-connections")) {
      const id = path.match(/\/mcp-connections\/([^/]+)/)?.[1];
      const current = id && records.get(id);
      if (id && !current) return new Response(null, { status: 404 });
      if (!init?.method || init.method === "GET") {
        if (!current) return new Response(null, { status: 404 });
        const tools = current.tool_count ? [{ name: "list_events" }, { name: "create_event" }] : [];
        return Response.json({ connection: { ...current, tools } });
      }
      if (readOnly) return new Response(null, { status: 403 });
      if (scenario === "checking" || scenario === "authorizing") return pendingResponse(init?.signal);
      if (init.signal?.aborted) throw new DOMException("Cancelled", "AbortError");
      if (connectionFailed) { connectionFailed = false; return new Response(null, { status: 503 }); }
      const entry = listing ?? (current ? current.directory_entry : undefined);
      const endpoint = entry?.endpoint ?? body.endpoint ?? (current && current.endpoint);
      if (!current && [...records.values()].some(row => row.endpoint === endpoint)) return new Response(null, { status: 409 });
      const registration = entry?.authentication.type === "oauth2" ? entry.authentication.registration : body.auth_method;
      const registrationMethod = registration === "preregistered" ? "own_client" : registration === "discover" ? "cimd" : registration;
      const record: RecordRow = {
        ...(current || office), id: id ?? "tools-" + ++nextId, endpoint,
        server_name: entry?.name ?? (current ? current.server_name : "Custom tools"),
        auth_method: oauth ? "oauth" : body.auth_method ?? (current ? current.auth_method : "none"),
        ...(oauth ? { oauth: { registration_method: registrationMethod, grant_type: "authorization_code",
          auth_method: body.credentials?.client_auth_method ?? "none" } } : body.auth_method ? { oauth: undefined } : {}),
        ...(entry ? { directory_id: entry.directory_id + "/" + entry.integration_id, directory_entry: entry } : {}),
        status: init.method === "DELETE" ? "revoked" : "connected",
        generation: current ? current.generation + (body.refresh_tools ? 0 : 1) : 1,
      };
      if (init.method === "DELETE") records.delete(record.id);
      else if (oauth) provisional = record;
      else records.set(record.id, record);
      if (oauth) return Response.json({ authorization_url: "https://auth.example.test/authorize", attempt_id: "fixture", connection_id: record.id });
      return Response.json({ connection: record }, { status: init.method === "POST" ? 201 : 200 });
    }
    const connections = [...records.values()];
    const response = await directory(input, init, connections);
    if (!path.endsWith("/integrations")) return response;
    const cursor = url.searchParams.get("cursor");
    if (first) {
      first = false;
      if (scenario === "directory-connections-error") return new Response(null, { status: 503 });
      if (["directory-loading", "directory-connections-loading"].includes(scenario)) return pendingResponse(init?.signal);
    }
    if (cursor && pageError) { pageError = false; return new Response(null, { status: 503 }); }
    if (cursor && scenario === "directory-page-loading") return pendingResponse(init?.signal);
    const data = await response.json();
    if (!data.page) {
      for (const record of connections.filter(row => row.status === "reconnect_required")) data.local_items.push({ id: "office", name: record.server_name, kind: "mcp",
        connection: { endpoint: record.endpoint }, connections: [], mcp_connections: [record], can_connect: false });
      return Response.json(data);
    }
    const category = url.searchParams.get("category");
    const q = url.searchParams.get("q")?.toLowerCase();
    const limit = scenario.startsWith("directory-page") || scenario === "directory-paginated" ? 1 : 20;
    const offset = Number(cursor);
    const candidates = scenario === "directory-search-versions" ? [...catalog.integrations, {
      ...catalog.integrations[0], id: "future", name: "Google Future", minimum_vxpipe_version: "0.2.0",
    }] : catalog.integrations;
    const matches = candidates.filter(item => !item.minimum_vxpipe_version ||
      item.minimum_vxpipe_version.localeCompare(data.installation_version, "en", { numeric: true }) <= 0).filter(item => q ? item.name.toLowerCase().includes(q) : category && item.category_ids.includes(category))
      .map(item => {
        const linked = connections.filter(row => row.endpoint === item.connection.endpoint);
        return { ...item, can_connect: !readOnly && !linked.length, connections: [], mcp_connections: linked,
        listing: { directory_id: catalog.directory_id, integration_id: item.id, entry_revision: item.revision,
          page: { scope: "tenant", limit, ...(category ? { category } : { q }), ...(cursor ? { cursor } : {}) } } };
      });
    const joined = new Set(matches.flatMap(item => item.mcp_connections.map(row => "mcp-" + row.id)));
    const rows = [...data.page.items.filter((row: { id: string }) => !joined.has(row.id)), ...matches];
    const items = rows.slice(offset, offset + limit);
    return Response.json({ ...data, page: { items, pagination: {
      total_items: rows.length, start_index: items.length ? offset + 1 : 0, end_index: offset + items.length,
      previous_cursor: offset ? String(offset - limit) : null, next_cursor: offset + limit < rows.length ? String(offset + limit) : null,
    } } });
  };
  return Object.assign(request, {
    completeAuthorization() {
      if (provisional) records.set(provisional.id, provisional);
      provisional = undefined;
    },
  });
}
