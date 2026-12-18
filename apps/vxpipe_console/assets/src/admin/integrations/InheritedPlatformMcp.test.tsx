import { permissionRows } from "../authentication/permissionRows";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { MemoryRouter } from "react-router";
import { afterEach, expect, test, vi } from "vitest";
import { CustomMcpDialog } from "./CustomMcpDialog";
import { IntegrationsDirectory } from "./IntegrationsDirectory";
import { saveOAuthDraft, takeOAuthDraft } from "./oauthDraft";
import { IntegrationsApp } from "../../IntegrationsApp";
import { PermissionEditor } from "../authentication/PermissionEditor";

afterEach(() => { cleanup(); sessionStorage.clear(); });

const endpoint = "https://mcp.example.test/mcp";
const dialogDefaults = { tenantKey: "tenant-a", csrfToken: "csrf", onClose: vi.fn(), onConnected: vi.fn(), onSessionExpired: vi.fn() };

test("inherited read-only OAuth shows read-only OAuth method without account editing controls", async () => {
  const connection = { id: "inherited-oauth", endpoint, serverName: "Inherited tools", authMethod: "oauth", generation: 3, status: "connected" as const, toolCount: 1, canEdit: false, ownerScope: "platform" as const };
  const fetchImpl = vi.fn(async () => Response.json({ connection: { ...connection, credential_fields: ["access_token"], tools: [{ name: "list_events" }] } }));
  render(<CustomMcpDialog {...dialogDefaults} connection={connection} fetchImpl={fetchImpl} />);
  expect(await screen.findByLabelText("Access token saved")).toBeInTheDocument();
  expect(screen.queryByText("Select authentication type")).not.toBeInTheDocument();
  expect(screen.queryByLabelText("Authentication Type")).not.toBeInTheDocument();
  expect(screen.getByText("OAuth")).toBeVisible();
  expect(screen.getByText("Platform connection")).toBeVisible();
  expect(screen.getByText("Inherited from platform")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Edit authentication" })).not.toBeInTheDocument();
});

test("tenant inventory uses View for inherited read-only rows", async () => {
  const saved = { id: "mcp-id", tenant_key: "platform", owner_scope: "platform", endpoint, server_name: "Inherited tools", auth_method: "oauth", generation: 1, status: "connected", tool_count: 0, can_edit: false };
  const inventory = { tenant: { key: "tenant-a", name: "Tenant A" }, installation_version: "0.1.0", directory_status: "local", connections: [], mcp_connections: [saved], page: null, fallback_items: [], local_items: [{ id: "mcp-mcp-id", kind: "mcp", name: "Inherited tools", connection: { endpoint }, connections: [], mcp_connections: [saved], can_connect: false }] };
  const fetcher = vi.fn(async (url: RequestInfo | URL) => Response.json(String(url).endsWith("/categories") ? { categories: [] } : inventory));
  render(<MemoryRouter initialEntries={["/t/tenant-a/services"]}><IntegrationsDirectory tenantKey="tenant-a" canManageMcps csrfToken="csrf" fetchImpl={fetcher} onManage={vi.fn()} /></MemoryRouter>);
  const row = await screen.findByRole("article", { name: "Inherited tools" });
  expect(row).toHaveTextContent("Inherited from platform");
  expect(screen.getByRole("button", { name: "View Inherited tools" })).toBeVisible();
  expect(screen.queryByRole("button", { name: "Manage Inherited tools" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Connect tenant account for Inherited tools" }));
  expect(within(screen.getByRole("dialog")).getByText("Tenant A").parentElement).toHaveTextContent("Tenant A tenant");
  expect(screen.getByLabelText("MCP server URL")).toHaveValue(endpoint);
  expect(screen.queryByRole("button", { name: "Disconnect" })).not.toBeInTheDocument();
});

test("platform custom MCP posts to the platform OAuth route", async () => {
  const handoff = { authorization_url: "https://auth.example.test/authorize", attempt_id: "attempt-id", connection_id: "connection-id" };
  const fetchImpl = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
    const body = JSON.parse(String(init?.body));
    if (String(url).endsWith("/mcp-discovery")) return Response.json({ discovery: { ...body, outcome: "oauth", suggested_method: "cimd", supported_grants: ["authorization_code"], issuers: ["https://auth.example.test"], resource: { scopes_supported: ["tools.read"] }, oauth_client: { callback_url: "https://console.example.test/oauth/mcp/callback", client_id: "https://console.example.test/oauth/client-metadata.json" }, oauth: { issuer: "https://auth.example.test", token_endpoint: "https://auth.example.test/token", authorization_endpoint: "https://auth.example.test/authorize", registration_endpoint: "https://auth.example.test/register", client_id_metadata_document_supported: true, token_endpoint_auth_methods_supported: ["none"] } } });
    if (String(url).endsWith("/mcp-oauth")) return Response.json(handoff, { status: 201 });
    return Response.json({ connection: { id: "saved", generation: 1 } }, { status: 201 });
  });
  const authorize = vi.fn();
  render(<CustomMcpDialog tenantKey={null} csrfToken="csrf" onClose={vi.fn()} onConnected={vi.fn()} onSessionExpired={vi.fn()} fetchImpl={fetchImpl} onAuthorize={authorize} returnTo="/platform/services/search?q=tools" />);
  fireEvent.change(screen.getByLabelText("MCP server URL"), { target: { value: endpoint } });
  await waitFor(() => expect(screen.getByLabelText("Authentication Type")).toHaveValue("cimd"));
  fireEvent.click(screen.getByRole("button", { name: "Connect" }));
  await waitFor(() => expect(authorize).toHaveBeenCalledOnce());
  const call = fetchImpl.mock.calls.find(([url]) => String(url).endsWith("/mcp-oauth"));
  expect(String(call?.[0])).toBe("/api/platform/mcp-oauth");
  expect(JSON.parse(String(call?.[1]?.body))).toMatchObject({ endpoint, return_to: "/platform/services/search?q=tools" });
});

test("platform OAuth draft save and recovery round-trips only for the platform scope", () => {
  const platformReturnTo = "/platform/services/search?q=tools";
  const platformIdentity = { actorId: "actor", tenantKey: null, attemptId: "attempt" };
  expect(saveOAuthDraft({ ...platformIdentity, connectionId: "connection", returnTo: platformReturnTo, draft: { endpoint, method: "cimd" } })).toBe(true);
  expect(takeOAuthDraft(platformIdentity)?.returnTo).toBe(platformReturnTo);
  expect(saveOAuthDraft({ ...platformIdentity, connectionId: "connection", returnTo: platformReturnTo, draft: { endpoint, method: "cimd" } })).toBe(true);
  expect(takeOAuthDraft({ ...platformIdentity, tenantKey: "platform" as unknown as null })).toBeNull();
  sessionStorage.clear();
  const literalIdentity = { actorId: "actor", tenantKey: "platform", attemptId: "attempt" };
  const literalReturnTo = "/t/platform/services/search?q=tools";
  expect(saveOAuthDraft({ ...literalIdentity, connectionId: "connection", returnTo: literalReturnTo, draft: { endpoint, method: "cimd" } })).toBe(true);
  expect(takeOAuthDraft(literalIdentity)?.returnTo).toBe(literalReturnTo);
  expect(takeOAuthDraft({ ...literalIdentity, tenantKey: null })).toBeNull();
  sessionStorage.clear();
  expect(saveOAuthDraft({ ...platformIdentity, connectionId: "connection", returnTo: literalReturnTo, draft: { endpoint, method: "cimd" } })).toBe(false);
  expect(saveOAuthDraft({ ...literalIdentity, connectionId: "connection", returnTo: platformReturnTo, draft: { endpoint, method: "cimd" } })).toBe(false);
});

test("platform reader cannot change grants in the permission editor", () => {
  render(<PermissionEditor rows={permissionRows([{ permission: "platform_services.read", scope: "installation" }])} />);
  expect(screen.getByRole("checkbox", { name: "Read Platform services" })).toBeDisabled();
  expect(screen.getByRole("checkbox", { name: "Write Platform services" })).toBeDisabled();
});

test("tenant writer overrides inherited platform connection through the custom form", async () => {
  const connection = { id: "inherited-static", endpoint, serverName: "Inherited tools", authMethod: "bearer", generation: 1, status: "connected" as const, toolCount: 0, canEdit: false, ownerScope: "platform" as const };
  const fetchImpl = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === "POST") return Response.json({ connection: { id: "tenant-override", generation: 1 } }, { status: 201 });
    return Response.json({ connection: { ...connection, tools: [] } });
  });
  const onConnected = vi.fn();
  render(<CustomMcpDialog {...dialogDefaults} connection={connection} fetchImpl={fetchImpl} allowTenantOverride onConnected={onConnected} />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect tenant account" }));
  expect(screen.getByLabelText("MCP server URL")).toHaveDisplayValue(endpoint);
  expect(screen.getByLabelText("Authentication Type")).toBeVisible();
  fireEvent.change(screen.getByLabelText("Authentication Type"), { target: { value: "bearer" } });
  fireEvent.change(screen.getByLabelText("Bearer token"), { target: { value: "tenant-token" } });
  fireEvent.click(screen.getByRole("button", { name: "Connect" }));
  await waitFor(() => expect(onConnected).toHaveBeenCalled());
  const call = fetchImpl.mock.calls.find(([, init]) => init?.method === "POST");
  expect(String(call?.[0])).toBe("/api/tenants/tenant-a/mcp-connections");
  expect(JSON.parse(String(call?.[1]?.body))).toMatchObject({ endpoint, auth_method: "bearer" });
});

test("platform reader inventory hides MCP mutation controls", async () => {
  const row = { id: "provider-google", kind: "provider", name: "Google AI Studio", connection: { provider_id: "google" }, can_connect: false, connections: [] };
  const fetchImpl = vi.fn(async () => Response.json({ tenant: null, installation_version: "0.1.0", directory_status: "local", connections: [], page: null, local_items: [row], fallback_items: [] }));
  render(<MemoryRouter initialEntries={["/platform/services"]}><IntegrationsApp scope={{ kind: "platform" }} csrfToken="csrf" canEdit={false} canManageMcps={false} fetchImpl={fetchImpl} onNavigate={vi.fn()} /></MemoryRouter>);
  await screen.findByRole("heading", { name: "Google AI Studio" });
  expect(screen.queryByRole("button", { name: "Connect MCP" })).not.toBeInTheDocument();
});
