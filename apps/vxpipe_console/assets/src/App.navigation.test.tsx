import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { App } from "./App";
import { modelCatalogFixture } from "./admin/modelCatalogFixtures";

vi.mock("@vxpipe/react", () => ({ CallConsole: () => <div>Call inspector</div> }));
vi.mock("./FlowEditorRoute", () => ({ FlowEditorRoute: () => <main>Flow editor</main> }));
afterEach(() => { cleanup(); window.history.replaceState({}, "", "/"); });

const key = "AAAAAAAAAAAAAAAA";
const other = "BBBBBBBBBBBBBBBB";
const capability = { read: true, write: false };
const tenant = (key: string) => ({ key, name: key === other ? "Beta" : "Acme", dashboard_path: `/t/${key}/dashboard`, capabilities: { calls: capability, flows: capability, services: capability, api_keys: capability } });
const user = { id: "user", email: "operator@example.test", enabled: true, roleId: "role", memberships: [{ tenantId: key, access: "read" }, { tenantId: other, access: "read" }] };
const role = { id: "role", name: "Reader", grants: ["calls.read", "flows.read", "tenant_services.read", "tenant_services.read"].map(permission => ({ permission, scope: "assigned_tenants" })) };
const response = (data: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(data), { status }));
function fetcher({ directoryAccess = true, callsError = false } = {}) {
  return vi.fn((input: RequestInfo | URL) => {
    const url = new URL(String(input), "http://localhost");
    const selected = url.searchParams.get("tenant");
    if (url.pathname === "/auth/api/status") return response({ status: "complete" });
    if (url.pathname === "/admin/api/session") return response({ user, role });
    if (url.pathname === "/admin/api/navigation") return response({ actor: { id: "user", kind: "member" }, tenant_scope: "assigned", directory_access: directoryAccess, landing_path: "/tenants", directory_path: "/tenants", platform_destinations: [], tenant: selected ? tenant(selected) : null });
    if (url.pathname === "/api/tenants") {
      const keys = url.searchParams.get("q")?.toLowerCase().includes("beta") ? [other] : [key, other];
      return response({ items: keys.map(key => ({ ...tenant(key), tenant_key: key, created_at: "2026-10-13T00:00:00Z" })), pagination: { page: 1, page_size: 25, total: keys.length, total_pages: 1, has_next: false } });
    }
    const routeKey = url.pathname.split("/")[url.pathname.startsWith("/api/") ? 3 : 4] ?? key;
    if (url.pathname.endsWith("/dashboard")) return response({ tenant: tenant(routeKey), recent_calls: callsError ? { status: "unavailable" } : { status: "ready", calls: [] } });
    if (url.pathname.endsWith("/flows")) return response({ tenant: tenant(routeKey), flows: [], pagination: { page: 1, page_size: 25, total: 0, total_pages: 0 } });
    return response({}, 503);
  });
}

test("returning to the browser preserves the API-key form and revealed key without fetching", async () => {
  window.history.replaceState({}, "", "/api-keys/new");
  const base = fetcher();
  const issued = { id: "example-key", name: "Receptionist", kind: "full", last_four: "test", tenant: { key, name: "Acme" }, created_at: "2026-11-11T12:00:00Z", can_revoke: true };
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), "http://localhost");
    if (url.pathname === "/admin/api/navigation") return response({ actor: { id: user.id, kind: "member" }, tenant_scope: "assigned", directory_access: true, landing_path: "/tenants", directory_path: "/tenants", platform_destinations: [{ id: "api_keys", label: "API Keys", path: "/api-keys" }], tenant: null });
    if (url.pathname === "/api/api-keys/tenants") return response({ tenants: [{ key, name: "Acme" }], pagination: { has_next: false } });
    if (url.pathname === "/api/api-keys" && init?.method === "POST") return response({ key: issued, secret: "nonfunctional-example-key" });
    if (url.pathname === "/api/api-keys") return response({ keys: [], creatable_kinds: ["calls", "full", "platform"], pagination: { page: 1, has_next: false } });
    return base(input);
  });
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  fireEvent.change(await screen.findByLabelText("Name"), { target: { value: "Receptionist" } });
  fireEvent.change(screen.getByLabelText("Access type"), { target: { value: "full" } });
  fireEvent.click(screen.getByRole("combobox", { name: "Tenant" }));
  fireEvent.click(await screen.findByRole("option", { name: "Acme" }));
  const beforeFocus = fetchImpl.mock.calls.length;
  await act(async () => { fireEvent(window, new Event("blur")); fireEvent(window, new Event("focus")); });
  expect(fetchImpl).toHaveBeenCalledTimes(beforeFocus);
  expect(screen.getByLabelText("Name")).toHaveValue("Receptionist");
  expect(screen.getByLabelText("Access type")).toHaveValue("full");
  expect(screen.getByRole("combobox", { name: "Tenant" })).toHaveTextContent("Acme");
  expect(screen.queryByRole("status", { name: "Loading API keys" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Create API key" }));
  expect(await screen.findByLabelText("API key")).toHaveValue("nonfunctional-example-key");
  await waitFor(() => expect(screen.queryByRole("status", { name: "Loading API keys" })).not.toBeInTheDocument());
  const afterCreate = fetchImpl.mock.calls.length;
  await act(async () => { fireEvent(window, new Event("blur")); fireEvent(window, new Event("focus")); });
  expect(fetchImpl).toHaveBeenCalledTimes(afterCreate);
  expect(screen.getByLabelText("API key")).toHaveValue("nonfunctional-example-key");
});

test("canonical dashboard uses the shared rail, server capabilities and real links", async () => {
  window.history.replaceState({}, "", `/t/${key}/dashboard`);
  render(<App csrfToken="csrf" fetchImpl={fetcher()} />);
  expect(await screen.findByRole("heading", { name: "Dashboard" })).toBeVisible();
  const rail = await screen.findByRole("complementary", { name: "Console navigation" });
  expect(within(rail).getByRole("combobox", { name: "Switch tenant" })).toHaveTextContent("Acme");
  expect(within(rail).getByRole("link", { name: "Calls" })).toHaveAttribute("href", `/t/${key}/calls`);
  expect(within(rail).getByRole("link", { name: "Settings" })).toHaveAttribute("href", "/account");
  expect(screen.queryByRole("navigation", { name: "Platform" })).not.toBeInTheDocument();
  expect(screen.getByText("No calls yet")).toBeVisible();
  expect(screen.queryByText(key)).not.toBeInTheDocument();
});

test("Demo reopens onboarding until dashboard completion succeeds", async () => {
  const dashboard = `/t/${key}/dashboard`;
  window.history.replaceState({}, "", dashboard);
  const base = fetcher();
  let pending = true;
  let saveAvailable = false;
  const fetchImpl = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), "http://localhost");
    if (url.pathname === "/admin/api/navigation") {
      const projection = await (await base(input)).json();
      if (projection.tenant?.key === key) projection.tenant.onboarding_pending = pending;
      return response(projection);
    }
    if (url.pathname === "/admin/api/session") return response({ user, role: { ...role, kind: "superadmin" } });
    if (url.pathname === "/api/onboarding/demo-tenant") {
      return response({ mcp_endpoint: "https://install.example.com/mcp", tenant: { key, name: "Demo", created_at: "2026-10-13T00:00:00Z" } });
    }
    if (url.pathname.endsWith("/service-bindings")) return response({
      tenant: { key, name: "Demo" }, bindings: [], model_catalog: modelCatalogFixture, provider_capabilities: {},
    });
    if (url.pathname === "/api/onboarding/demo-tenant/complete") {
      expect(init?.method).toBe("POST");
      expect(JSON.parse(String(init?.body))).toEqual({ tenant_key: key });
      if (!saveAvailable) return response({}, 503);
      pending = false;
      return new Response(null, { status: 204 });
    }
    return base(input);
  });
  const first = render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect MCP" }));
  fireEvent.click(await screen.findByRole("button", { name: "Go to dashboard" }));
  expect(await screen.findByRole("alert")).toHaveTextContent("Could not finish onboarding");
  expect(window.location.pathname).toBe("/getting-started");
  saveAvailable = true;
  fireEvent.click(screen.getByRole("button", { name: "Go to dashboard" }));
  expect(await screen.findByRole("heading", { name: "Dashboard" })).toBeVisible();
  first.unmount();
  window.history.replaceState({}, "", dashboard);
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  expect(await screen.findByRole("heading", { name: "Dashboard" })).toBeVisible();
});

test("switching tenants discards a pending dashboard and its late call failure", async () => {
  window.history.replaceState({}, "", `/t/${key}/dashboard`);
  const base = fetcher();
  let resolveFirst!: (result: Response) => void;
  const first = new Promise<Response>(resolve => { resolveFirst = resolve; });
  let signal: AbortSignal | null | undefined;
  const fetchImpl = (input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input).endsWith(`/${key}/dashboard`)) {
      signal = init?.signal;
      return first;
    }
    return base(input);
  };
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  expect(await screen.findByRole("status", { name: "Loading dashboard" })).toBeVisible();
  fireEvent.click(screen.getByRole("combobox", { name: "Switch tenant" }));
  fireEvent.click(await screen.findByRole("option", { name: /Beta/ }));
  expect(await screen.findByText("No calls yet")).toBeVisible();
  expect(signal?.aborted).toBe(true);
  await act(async () => {
    resolveFirst(await response({ tenant: tenant(key), recent_calls: { status: "unavailable" } }));
  });
  expect(screen.getByRole("link", { name: "View all calls" })).toHaveAttribute("href", `/t/${other}/calls`);
  expect(screen.getByText("No calls yet")).toBeVisible();
});

test("remote tenant search switches from a resource page to the chosen dashboard", async () => {
  window.history.replaceState({}, "", `/t/${key}/flows`);
  const fetchImpl = fetcher();
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  await waitFor(() => expect(screen.getByRole("combobox", { name: "Switch tenant" })).toHaveTextContent("Acme"));
  fireEvent.click(screen.getByRole("combobox", { name: "Switch tenant" }));
  fireEvent.change(screen.getByRole("combobox", { name: "Search tenants" }), { target: { value: "Beta" } });
  await waitFor(() => expect(fetchImpl).toHaveBeenCalledWith(expect.stringContaining("q=Beta"), expect.objectContaining({ signal: expect.any(AbortSignal) })));
  fireEvent.click(await screen.findByRole("option", { name: /Beta/ }));
  await waitFor(() => expect(window.location.pathname).toBe(`/t/${other}/dashboard`));
  expect(await screen.findByRole("heading", { name: "Dashboard" })).toBeVisible();
});

test("legacy directory redirects and renders no-access without fetching tenants", async () => {
  window.history.replaceState({}, "", "/my-tenants?q=Acme");
  const fetchImpl = fetcher({ directoryAccess: false });
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  expect(await screen.findByRole("heading", { name: "Tenants" })).toBeVisible();
  expect(screen.getByText("No tenant access")).toBeVisible();
  await waitFor(() => expect(window.location.pathname + window.location.search).toBe("/tenants?q=Acme"));
  expect(fetchImpl.mock.calls.some(([input]) => new URL(String(input), "http://localhost").pathname === "/api/tenants")).toBe(false);
});

test("partial dashboard failure stays distinct from empty without a retry button", async () => {
  window.history.replaceState({}, "", `/t/${key}/dashboard`);
  render(<App csrfToken="csrf" fetchImpl={fetcher({ callsError: true })} />);
  expect(await screen.findByText("Recent calls unavailable")).toBeVisible();
  expect(screen.queryByText("No calls yet")).not.toBeInTheDocument();
  expect(screen.queryByRole("button", { name: "Try again" })).not.toBeInTheDocument();
});

test("editor and history routes do not mount the private navigation", async () => {
  for (const path of [`/admin/tenants/${key}/flows/new`, `/admin/tenants/${key}/calls/call-id`]) {
    window.history.replaceState({}, "", path);
    const fetchImpl = fetcher();
    const view = render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
    await waitFor(() => expect(view.container.querySelector("main")).not.toBeNull());
    expect(screen.queryByRole("complementary", { name: "Console navigation" })).not.toBeInTheDocument();
    expect(fetchImpl.mock.calls.some(([input]) => String(input).startsWith("/admin/api/navigation"))).toBe(false);
    view.unmount();
  }
});

test("API-key-only permission exposes Integrations without Calls or Flows", async () => {
  window.history.replaceState({}, "", `/t/${key}/dashboard`);
  const base = fetcher();
  const fetchImpl = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const value = await base(input);
    if (String(input).includes("/navigation") || String(input).endsWith("/dashboard")) {
      const body = await value.json();
      body.tenant.capabilities.calls = { read: false, write: false };
      body.tenant.capabilities.flows = { read: false, write: false };
      body.tenant.capabilities.services = { read: false, write: false };
      delete body.recent_calls;
      return response(body);
    }
    void init;
    return value;
  });
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  const rail = await screen.findByRole("complementary");
  await waitFor(() => expect(within(rail).getByRole("link", { name: "Integrations" })).toBeVisible());
  expect(within(rail).queryByRole("link", { name: "Calls" })).not.toBeInTheDocument();
  expect(within(rail).queryByRole("link", { name: "Flows" })).not.toBeInTheDocument();
  expect(screen.queryByRole("region", { name: "Recent calls" })).not.toBeInTheDocument();
});

test("navigating after tenant revocation clears old workspace data and resolves a fresh landing", async () => {
  window.history.replaceState({}, "", `/t/${key}/dashboard`);
  const base = fetcher();
  let revoked = false;
  const fetchImpl = vi.fn((input: RequestInfo | URL) => {
    if (revoked && String(input).startsWith("/admin/api/navigation?")) return response({}, 404);
    if (revoked && String(input) === "/admin/api/navigation") return response({ actor: { id: "user", kind: "member" }, tenant_scope: "assigned", directory_access: false, landing_path: "/tenants", directory_path: "/tenants", platform_destinations: [], tenant: null });
    return base(input);
  });
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  await screen.findByText("No calls yet");
  revoked = true;
  fireEvent.click(screen.getByRole("link", { name: "Flows" }));
  expect(await screen.findByText("No tenant access")).toBeVisible();
  expect(window.location.pathname).toBe("/tenants");
  expect(screen.queryByText("Acme")).not.toBeInTheDocument();
});

test("a late tenant-search response cannot replace a newer query", async () => {
  window.history.replaceState({}, "", `/t/${key}/dashboard`);
  const base = fetcher();
  let resolveOld: (response: Response) => void = () => {};
  let oldSignal: AbortSignal | undefined;
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input).includes("q=Acme")) {
      oldSignal = init?.signal ?? undefined;
      return new Promise<Response>(resolve => { resolveOld = resolve; });
    }
    return base(input);
  });
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  await screen.findByText("No calls yet");
  fireEvent.click(screen.getByRole("combobox", { name: "Switch tenant" }));
  const search = screen.getByRole("combobox", { name: "Search tenants" });
  fireEvent.change(search, { target: { value: "Acme" } });
  await waitFor(() => expect(oldSignal).toBeDefined());
  fireEvent.change(search, { target: { value: "Beta" } });
  await screen.findByRole("option", { name: /Beta/ });
  expect(oldSignal?.aborted).toBe(true);
  resolveOld(await response({ items: [{ tenant_key: key, name: "Old result", created_at: "2026-10-13T00:00:00Z" }], pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 } }));
  await waitFor(() => expect(screen.getByRole("option", { name: /Beta/ })).toBeVisible());
  expect(screen.queryByRole("option", { name: /Old result/ })).not.toBeInTheDocument();
});

test("navigating to a revoked resource denies access even when other tenant access remains", async () => {
  window.history.replaceState({}, "", `/t/${key}/dashboard`);
  let revoked = false;
  const base = fetcher();
  const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
    const result = await base(input);
    if (revoked && String(input).startsWith("/admin/api/navigation?")) {
      const body = await result.json();
      body.tenant.capabilities.flows = { read: false, write: false };
      return response(body);
    }
    return result;
  });
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  await screen.findByText("No calls yet");
  revoked = true;
  fireEvent.click(screen.getByRole("link", { name: "Flows" }));
  expect(await screen.findByRole("heading", { name: "Access unavailable" })).toBeVisible();
  expect(screen.queryByText("No flows yet")).not.toBeInTheDocument();
});

test("returning to the tenant directory loads current tenant access", async () => {
  window.history.replaceState({}, "", "/tenants");
  let revoked = false;
  const base = fetcher();
  const fetchImpl = vi.fn((input: RequestInfo | URL) => revoked && String(input).startsWith("/api/tenants?")
    ? response({ items: [{ tenant_key: other, name: "Beta", created_at: "2026-10-13T00:00:00Z" }], pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 } }) : base(input));
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  await screen.findByRole("link", { name: "View Acme" });
  fireEvent.click(screen.getByRole("link", { name: "View Beta" }));
  await screen.findByText("No calls yet");
  revoked = true;
  fireEvent.click(screen.getByRole("link", { name: "Tenants" }));
  await waitFor(() => expect(screen.queryByRole("link", { name: "View Acme" })).not.toBeInTheDocument());
  expect(await screen.findByRole("link", { name: "View Beta" })).toBeVisible();
});

test("session expiry on the next navigation clears private navigation and account identity", async () => {
  window.history.replaceState({}, "", `/t/${key}/dashboard`);
  let expired = false;
  const base = fetcher();
  const onSessionExpired = vi.fn();
  const fetchImpl = vi.fn((input: RequestInfo | URL) => expired && String(input).startsWith("/admin/api/navigation") ? response({}, 401) : base(input));
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} onSessionExpired={onSessionExpired} />);
  await screen.findByText("No calls yet");
  expect(screen.getByText("operator@example.test")).toBeVisible();
  expired = true;
  fireEvent.click(screen.getByRole("link", { name: "Flows" }));
  await waitFor(() => expect(onSessionExpired).toHaveBeenCalledOnce());
  expect(screen.queryByText("operator@example.test")).not.toBeInTheDocument();
  expect(screen.queryByRole("navigation", { name: "Tenant" })).not.toBeInTheDocument();
});

test.each([true, false])("named tenant creation skips Demo and respects service access (%s)", async serviceAccess => {
  window.history.replaceState({}, "", "/tenants");
  const base = fetcher();
  const grants = [{ permission: "tenants.write", scope: "installation" }];
  if (serviceAccess) grants.push({ permission: "tenant_services.read", scope: "all_tenants" });
  const fetchImpl = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input) === "/admin/api/session") return response({ user: { ...user, memberships: [] }, role: { ...role, grants } });
    if (String(input) === "/api/tenants" && init?.method === "POST") return response({ tenant: { key: other, name: "Beta", created_at: "2026-10-13T00:00:00Z", dashboard_path: `/t/${other}/dashboard` } }, 201);
    if (String(input).startsWith("/admin/api/navigation?")) {
      const projection = await (await base(input)).json();
      if (projection.tenant) {
        projection.tenant.can_edit = true;
        projection.tenant.capabilities.services.read = serviceAccess;
      }
      return response(projection);
    }
    if (String(input) === `/api/onboarding/tenants/${other}`) return response({
      tenant: { key: other, name: "Beta", created_at: "2026-10-13T00:00:00Z" },
      mcp_endpoint: "https://install.example.com/mcp",
    });
    if (String(input) === `/api/tenants/${other}/service-bindings`) return response({
      tenant: { key: other, name: "Beta" }, bindings: [], model_catalog: modelCatalogFixture, provider_capabilities: {},
    });
    return base(input);
  });
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  fireEvent.click(await screen.findByRole("link", { name: "New tenant" }));
  fireEvent.change(await screen.findByRole("textbox", { name: "Give your tenant a name" }), { target: { value: "Beta" } });
  fireEvent.click(screen.getByRole("button", { name: "Create tenant" }));
  if (serviceAccess) {
    expect(await screen.findByRole("heading", { name: "Beta is ready" })).toBeVisible();
    expect(window.location.pathname).toBe(`/t/${other}/getting-started`);
    expect(screen.queryByText("Demo tenant")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Connect MCP" }));
    fireEvent.click(await screen.findByRole("button", { name: "Go to dashboard" }));
  }
  expect(fetchImpl.mock.calls.some(([url]) => String(url).includes("/demo-tenant"))).toBe(false);
  await waitFor(() => expect(window.location.pathname).toBe(`/t/${other}/dashboard`));
  if (!serviceAccess) expect(fetchImpl.mock.calls.some(([url]) => String(url).includes("/onboarding/"))).toBe(false);
  expect(fetchImpl).toHaveBeenCalledWith("/api/tenants", expect.objectContaining({ method: "POST", body: JSON.stringify({ name: "Beta" }), headers: expect.objectContaining({ "x-csrf-token": "csrf" }) }));
});

test("readers cannot open the tenant creation form", async () => {
  window.history.replaceState({}, "", "/tenants/new");
  render(<App csrfToken="csrf" fetchImpl={fetcher()} />);
  expect(await screen.findByRole("heading", { name: "Access unavailable" })).toBeVisible();
  expect(screen.queryByRole("textbox", { name: "Give your tenant a name" })).not.toBeInTheDocument();
});

test("tenant directory searches remotely and shows creation dates", async () => {
  window.history.replaceState({}, "", "/tenants");
  const fetchImpl = fetcher();
  render(<App csrfToken="csrf" fetchImpl={fetchImpl} />);
  await screen.findByRole("link", { name: "View Acme" });
  expect(screen.getAllByText(/^Created /)).toHaveLength(2);
  expect(screen.queryByRole("link", { name: "New tenant" })).not.toBeInTheDocument();
  fireEvent.change(screen.getByRole("textbox", { name: "Find a tenant" }), { target: { value: "Beta" } });
  await waitFor(() => expect(screen.queryByRole("link", { name: "View Acme" })).not.toBeInTheDocument());
  expect(await screen.findByRole("link", { name: "View Beta" })).toBeVisible();
  expect(fetchImpl).toHaveBeenCalledWith(expect.stringContaining("q=Beta"), expect.anything());
});
