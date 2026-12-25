import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { MemoryRouter } from "react-router";
import { afterEach, describe, expect, it, vi } from "vitest";
import { IntegrationsDirectory } from "./IntegrationsDirectory";

afterEach(cleanup);

const row = { id: "provider-google", kind: "provider", name: "Google AI Studio", connection: { provider_id: "google" }, can_connect: true, connections: [] };
const local = { tenant: null, installation_version: "0.1.0", directory_status: "local", connections: [], page: null, local_items: [row], fallback_items: [] };
const page = { ...local, directory_status: "available", local_items: [], page: { items: [row], pagination: { total_items: 2, start_index: 1, end_index: 1, next_cursor: "opaque+/=", previous_cursor: null } } };
const response = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status });

describe("production integrations directory", () => {
  it("uses the stored native logo and falls back to the bundled artwork if it fails", async () => {
    const logo = "https://storage.vxpipe.com/icons/google-ai/logo.png";
    const inventory = { ...page, page: { ...page.page, items: [{ ...row, id: "google-ai", asset_key: "google-ai", asset_format: "png", logo_url: "https://vendor.invalid/bad.png" }] } };
    render(<MemoryRouter initialEntries={["/platform/services/ai"]}><IntegrationsDirectory tenantKey={null} fetchImpl={async () => response(inventory)} onManage={vi.fn()} /></MemoryRouter>);
    const card = await screen.findByRole("article", { name: row.name });
    const image = card.querySelector("img")!;
    expect(image).toHaveAttribute("src", logo);
    expect(image).toHaveAttribute("referrerpolicy", "no-referrer");
    fireEvent.error(image);
    expect(card.querySelector("img")).toHaveAttribute("src", expect.stringContaining("google-ai-studio"));
    fireEvent.error(card.querySelector("img")!);
    expect(card.querySelector("img")).toBeNull();
  });

  it("ignores vendor source URLs and uses bundled icons when no logo is published", async () => {
    const mistral = { ...row, id: "mistral", name: "Mistral", connection: { provider_id: "mistral" }, asset_key: "..", asset_format: "png", icon_url: "https://mistral.ai/favicon.ico" };
    const morse = { ...row, id: "morse-code-api", name: "MorseCode API", connection: { provider_id: "morse_code_api" } };
    const inventory = { ...local, local_items: [mistral, morse] };
    render(<MemoryRouter initialEntries={["/platform/services/ai"]}><IntegrationsDirectory tenantKey={null} fetchImpl={async () => response(inventory)} onManage={vi.fn()} /></MemoryRouter>);
    const brand = await screen.findByRole("article", { name: "Mistral" });
    expect(brand.querySelector("img")).toHaveAttribute("src", expect.stringContaining("mistral.png"));
    const fallback = screen.getByRole("article", { name: "MorseCode API" });
    expect(fallback.querySelector("img")).toBeNull();
    expect(fallback.querySelector("[data-logo-source]")).toHaveAttribute("data-logo-source", "placeholder");
  });

  it.each([
    ["/platform/services/ai", "AI models"],
    ["/platform/services/search?q=model", "Search results"],
  ])("shows TypeSafe alongside the other providers on %s", async (path, sectionName) => {
    const typeSafe = { ...row, id: "provider-jev", name: "TypeSafe", connection: { provider_id: "jev" }, capabilities: ["decisions"] };
    const zenmux = { ...row, id: "zenmux", name: "ZenMux", connection: { provider_id: "zenmux" } };
    const inventory = { ...page, local_items: [typeSafe], page: { items: [row, zenmux],
      pagination: { total_items: 2, start_index: 1, end_index: 2, next_cursor: null, previous_cursor: null } } };
    render(<MemoryRouter initialEntries={[path]}><IntegrationsDirectory tenantKey={null} fetchImpl={async () => response(inventory)} onManage={vi.fn()} /></MemoryRouter>);

    const section = within(await screen.findByRole("region", { name: sectionName }));
    expect(section.getByRole("article", { name: "Google AI Studio" })).toBeVisible();
    expect(section.getByRole("article", { name: "TypeSafe" })).toHaveTextContent("Decisions");
    expect(screen.getAllByRole("article", { name: "TypeSafe" })).toHaveLength(1);
    expect(section.getAllByRole("article").map(item => item.getAttribute("aria-label"))).toEqual(["Google AI Studio", "TypeSafe", "ZenMux"]);
    expect(screen.getByText("1–3 of 3")).toBeVisible();
  });

  it("shows ZenMux capabilities without speech language guidance", async () => {
    const zenmux = { ...row, id: "provider-zenmux", name: "ZenMux", connection: { provider_id: "zenmux" }, capabilities: ["llm", "tts"] };
    const inventory = { ...page, page: { ...page.page, items: [zenmux] } };
    render(<MemoryRouter initialEntries={["/platform/services/ai"]}><IntegrationsDirectory tenantKey={null} fetchImpl={async () => response(inventory)} onManage={vi.fn()} /></MemoryRouter>);

    const card = await screen.findByRole("article", { name: "ZenMux" });
    expect(screen.getByRole("navigation", { name: "Integration breadcrumb" })).toHaveTextContent("Integrations / AI models");
    expect(card).toHaveTextContent("Text-to-speech");
    expect(card).not.toHaveTextContent("ZenMux uses the language of the input text.");
  });

  it("replaces failed directory logos with a neutral icon and retries a new logo URL", async () => {
    let format = "png";
    const fetcher = vi.fn(async (url: RequestInfo | URL) => response(String(url).endsWith("/categories") ? { categories: [] } : {
      ...page, tenant: { key: "tenant-a", name: "Tenant A" }, mcp_connections: [],
      page: { ...page.page, items: [{ id: "tools", kind: "mcp", name: "Tools server", connection: { endpoint: "https://mcp.example.test/mcp" }, connections: [], mcp_connections: [], can_connect: false, asset_key: "tools", asset_format: format }] },
    }));
    const view = (revision: number) => <MemoryRouter initialEntries={["/t/tenant-a/services/calendar"]}><IntegrationsDirectory tenantKey="tenant-a" fetchImpl={fetcher} onManage={vi.fn()} revision={revision} /></MemoryRouter>;
    const { rerender } = render(view(1));
    const article = await screen.findByRole("article", { name: "Tools server" });
    const image = article.querySelector("img")!;
    expect(image).toHaveAttribute("referrerpolicy", "no-referrer");
    fireEvent.error(image);
    expect(article.querySelector("img")).toBeNull();
    expect(article.querySelector("svg")).toHaveAttribute("aria-hidden", "true");
    format = "svg";
    rerender(view(2));
    await waitFor(() => expect(article.querySelector("img")).toHaveAttribute("src", "https://storage.vxpipe.com/icons/tools/logo.svg"));
  });

  it.each(["invalid_cursor", "cursor_mismatch"])("restarts %s pages while preserving the search", async code => {
    const fetcher = vi.fn(async (url: RequestInfo | URL) => String(url).includes("cursor=")
      ? response({ error: { code, message: "private upstream diagnostic" } }, 400) : response(page));
    render(<MemoryRouter initialEntries={["/platform/services?q=calendar&cursor=broken"]}><IntegrationsDirectory tenantKey={null} fetchImpl={fetcher} onManage={vi.fn()} /></MemoryRouter>);
    expect(await screen.findByText("This page link is no longer valid for these results.")).toBeInTheDocument();
    expect(screen.queryByText("private upstream diagnostic")).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Start from first page" }));
    await screen.findByRole("heading", { name: "Google AI Studio" });
    expect(fetcher.mock.calls.at(-1)?.[0]).toBe("/api/platform/integrations?q=calendar");
  });
  it("loads Connected locally and sends global search without a category", async () => {
    const fetcher = vi.fn(async (url: RequestInfo | URL) => response(String(url).includes("q=") ? page : local));
    const manage = vi.fn();
    render(<MemoryRouter initialEntries={["/platform/services"]}><IntegrationsDirectory tenantKey={null} fetchImpl={fetcher} onManage={manage} /></MemoryRouter>);
    expect(await screen.findByRole("heading", { name: "Google AI Studio" })).toBeInTheDocument();
    expect(fetcher.mock.calls[0][0]).toBe("/api/platform/integrations?category=connected");
    fireEvent.click(screen.getByRole("button", { name: "Connect Google AI Studio" }));
    expect(manage).toHaveBeenCalledWith("google", undefined);
    fireEvent.change(screen.getByRole("searchbox"), { target: { value: "google" } });
    await waitFor(() => expect(fetcher.mock.calls.some(([url]) => String(url) === "/api/platform/integrations?q=google")).toBe(true));
    expect(screen.queryByRole("button", { name: "Connect MCP" })).not.toBeInTheDocument();
  });

  it("keeps the current page and retries the failed cursor", async () => {
    let failed = true;
    const fetcher = vi.fn(async (url: RequestInfo | URL) => {
      if (String(url).includes("cursor=") && failed) return response({ error: { code: "unavailable" } }, 503);
      return response(page);
    });
    render(<MemoryRouter initialEntries={["/platform/services/ai"]}><IntegrationsDirectory tenantKey={null} fetchImpl={fetcher} onManage={vi.fn()} /></MemoryRouter>);
    await screen.findByRole("heading", { name: "Google AI Studio" });
    fireEvent.click(screen.getByRole("button", { name: "Next" }));
    expect(await screen.findByRole("button", { name: "Retry page" })).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Google AI Studio" })).toBeInTheDocument();
    failed = false;
    fireEvent.click(screen.getByRole("button", { name: "Retry page" }));
    await waitFor(() => expect(screen.queryByRole("button", { name: "Retry page" })).not.toBeInTheDocument());
    expect(fetcher.mock.calls.at(-1)?.[0]).toContain("cursor=opaque%2B%2F%3D");
  });
});


it.each([
  { tenantKey: null, source: "platform", canEdit: false },
  { tenantKey: "tenant-a", source: "platform", canEdit: true },
])("does not offer credential removal for a read-only or inherited connection: %j", async ({ tenantKey, source, canEdit }) => {
  const binding = { provider: "google", name: "secondary", source, status: "connected", credential_id: "private-id", can_edit: canEdit };
  const inventory = { ...local, tenant: tenantKey ? { key: tenantKey, name: "Tenant A" } : null,
    connections: [binding], local_items: [{ ...row, can_connect: false, connections: [binding] }] };
  const fetcher = vi.fn(async (url: RequestInfo | URL) => response(String(url).endsWith("/categories") ? { categories: [] } : inventory));
  const remove = vi.fn();
  render(<MemoryRouter initialEntries={[tenantKey ? `/t/${tenantKey}/services` : "/platform/services"]}>
    <IntegrationsDirectory tenantKey={tenantKey} fetchImpl={fetcher} onManage={vi.fn()} onRemove={remove} />
  </MemoryRouter>);
  await screen.findByRole("article", { name: "Google AI Studio" });
  expect(screen.queryByRole("button", { name: /Remove/ })).not.toBeInTheDocument();
  expect(remove).not.toHaveBeenCalled();
  if (!canEdit) expect(screen.getByRole("button", { name: "Edit Google AI Studio" })).toBeDisabled();
});

it.each(["local", "unavailable"])("connects, manages and disconnects a tenant MCP with %s directory status", async directoryStatus => {
  let connected = false;
  const saved = { id: "mcp-id", tenant_key: "tenant-a", endpoint: "https://mcp.example.test/mcp", server_name: "Tools server", auth_method: "none", generation: 1, status: "connected", tool_count: 0, can_edit: true };
  const fetcher = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
    const path = String(url);
    if (path.endsWith("/categories")) return response({ categories: [] });
    if (init?.method === "POST" && path.endsWith("/mcp-connections")) { connected = true; return response({ connection: saved }, 201); }
    if (init?.method === "DELETE") { connected = false; return response({ connection: { ...saved, generation: 2, status: "revoked" } }); }
    if (path.endsWith("/mcp-connections/mcp-id")) return response({ connection: { ...saved, tools: [] } });
    return response({ ...local, directory_status: directoryStatus, local_items: [], tenant: { key: "tenant-a", name: "Tenant A" }, mcp_connections: connected ? [saved] : [], [directoryStatus === "local" ? "local_items" : "fallback_items"]: connected ? [{ id: "mcp-mcp-id", kind: "mcp", name: "Tools server", connection: { endpoint: saved.endpoint }, connections: [], mcp_connections: [saved], can_connect: false }] : [] });
  });
  render(<MemoryRouter initialEntries={["/t/tenant-a/services"]}><IntegrationsDirectory tenantKey="tenant-a" csrfToken="csrf" canManageMcps fetchImpl={fetcher} onManage={vi.fn()} /></MemoryRouter>);
  fireEvent.click(await screen.findByRole("button", { name: "Connect MCP" }));
  fireEvent.change(screen.getByLabelText("MCP server URL"), { target: { value: saved.endpoint } });
  fireEvent.change(screen.getByLabelText("Authentication Type"), { target: { value: "none" } });
  fireEvent.click(screen.getByRole("button", { name: "Connect" }));
  expect(await screen.findByRole("article", { name: "Tools server" })).toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Manage Tools server" }));
  expect(await screen.findByRole("dialog", { name: "Tools server" })).toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Disconnect" }));
  await waitFor(() => expect(screen.queryByRole("article", { name: "Tools server" })).not.toBeInTheDocument());
  expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
});

it("read-only tenant users can inspect saved MCPs but cannot connect or disconnect", async () => {
  const saved = { id: "mcp-id", tenant_key: "tenant-a", endpoint: "https://mcp.example.test/mcp", server_name: "Tools server", auth_method: "none", generation: 1, status: "connected", tool_count: 0, can_edit: false };
  const fetcher = vi.fn(async (url: RequestInfo | URL) => response(String(url).endsWith("/categories") ? { categories: [] } : String(url).endsWith("/mcp-id") ? { connection: { ...saved, tools: [] } } : { ...local, tenant: { key: "tenant-a", name: "Tenant A" }, mcp_connections: [saved], local_items: [{ id: "mcp-mcp-id", kind: "mcp", name: "Tools server", connection: { endpoint: saved.endpoint }, connections: [], mcp_connections: [saved], can_connect: false }] }));
  render(<MemoryRouter initialEntries={["/t/tenant-a/services"]}><IntegrationsDirectory tenantKey="tenant-a" csrfToken="csrf" canEdit={false} fetchImpl={fetcher} onManage={vi.fn()} /></MemoryRouter>);
  fireEvent.click(await screen.findByRole("button", { name: "Manage Tools server" }));
  expect(screen.queryByRole("button", { name: "Connect MCP" })).not.toBeInTheDocument();
  expect(screen.queryByRole("button", { name: "Disconnect" })).not.toBeInTheDocument();
});

it.each([true, false])("opens a locked listed form only with current MCP write authority (%s)", async canManageMcps => {
  const listed = { id: "calendar", revision: 1, name: "Calendar tools", kind: "mcp", can_connect: true, connections: [], mcp_connections: [],
    listing: { directory_id: "public", integration_id: "calendar", entry_revision: 1, page: { scope: "tenant", category: "calendar", limit: 20 } },
    connection: { endpoint: "https://calendar.example.test/mcp", authentication: { type: "bearer" } } };
  const fetchImpl = vi.fn(async (url: RequestInfo | URL) => response(String(url).endsWith("/categories") ? { categories: [] } : {
    ...page, tenant: { key: "tenant-a", name: "Tenant A" }, mcp_connections: [], page: { ...page.page, items: [listed] },
  }));
  render(<MemoryRouter initialEntries={["/t/tenant-a/services/calendar"]}><IntegrationsDirectory tenantKey="tenant-a" csrfToken="csrf" canManageMcps={canManageMcps} fetchImpl={fetchImpl} onManage={vi.fn()} /></MemoryRouter>);
  const button = await screen.findByRole("button", { name: "Connect Calendar tools" });
  if (canManageMcps) {
    expect(button).toBeEnabled();
    fireEvent.click(button);
    expect(screen.getByRole("dialog", { name: "Connect Calendar tools" })).toBeInTheDocument();
    expect(screen.getByLabelText("Bearer token")).toHaveAttribute("type", "password");
    expect(screen.queryByLabelText("MCP server URL")).not.toBeInTheDocument();
  } else {
    expect(button).toBeDisabled();
    fireEvent.click(button);
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
  }
});

it("enables an eligible listed OAuth connection using the existing dialog", async () => {
  const listed = { id: "calendar", revision: 1, name: "Calendar tools", kind: "mcp", can_connect: true, connections: [], mcp_connections: [],
    listing: { directory_id: "directory", integration_id: "calendar", entry_revision: 1, page: { scope: "tenant", limit: 20 } },
    connection: { endpoint: "https://calendar.example.test/mcp", authentication: { type: "oauth2", registration: "discover" } } };
  const fetcher = vi.fn(async (url: RequestInfo | URL) => response(String(url).endsWith("/categories") ? { categories: [] } : {
    ...page, tenant: { key: "tenant-a", name: "Tenant A" }, mcp_connections: [], page: { ...page.page, items: [listed] },
  }));
  render(<MemoryRouter initialEntries={["/t/tenant-a/services/calendar"]}><IntegrationsDirectory tenantKey="tenant-a" csrfToken="csrf" canManageMcps fetchImpl={fetcher} onManage={vi.fn()} /></MemoryRouter>);
  const connect = await screen.findByRole("button", { name: "Connect Calendar tools" });
  expect(connect).toBeEnabled();
  fireEvent.click(connect);
  expect(screen.getByRole("dialog")).toBeVisible();
  expect(screen.queryByText("OAuth setup unavailable")).not.toBeInTheDocument();
});

it("reads cached categories on Connected and refreshes only the sidebar on demand", async () => {
  let complete!: (result: Response) => void;
  const pending = new Promise<Response>(resolve => { complete = resolve; });
  const fetcher = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
    if (!String(url).endsWith("/categories")) return response({ ...local, tenant: { key: "tenant-a", name: "Tenant A" } });
    return new Headers(init?.headers).get("x-directory-mode") === "refresh" ? pending : response({ categories: [] });
  });
  render(<MemoryRouter initialEntries={["/t/tenant-a/services"]}><IntegrationsDirectory tenantKey="tenant-a" fetchImpl={fetcher} onManage={vi.fn()} /></MemoryRouter>);
  const row = await screen.findByRole("article", { name: "Google AI Studio" });
  const request = fetcher.mock.calls.find(([url]) => String(url).endsWith("/categories"));
  expect(new Headers(request?.[1]?.headers).get("x-directory-mode")).toBe("cached");
  expect(screen.getByRole("heading", { name: "Categories" })).toBeVisible();
  const refresh = screen.getByRole("button", { name: "Refresh categories" });
  fireEvent.click(refresh);
  expect(refresh).toBeDisabled();
  expect(screen.getByRole("status", { name: "Loading categories" })).toBeVisible();
  complete(response({ categories: [{ id: "crm", name: "CRM", integration_count: 7 }] }));
  expect(await screen.findByRole("link", { name: /CRM/ })).toBeVisible();
  expect(refresh).toBeEnabled();
  expect(row).toBeVisible();
  expect(fetcher.mock.calls.filter(([url]) => String(url).includes("/integrations?"))).toHaveLength(1);
});

it("manages SIP credentials through the tenant endpoint and keeps the saved password masked", async () => {
  const account = {id:"account",name:"Library",server:"pbx.example.test",port:5061,username:"2001",extension:"2001",
    auth:null, version:2, service:"asterisk_account", flows:0, status:"registered"};
  const updates: unknown[] = [];
  const fetcher = async (url: RequestInfo | URL, init?:RequestInit) => {
    if(String(url).includes("/sip-accounts")) {
      if(init?.method==="PUT") updates.push(JSON.parse(String(init.body)));
      return response({accounts:[account],account});
    }
    return response(String(url).endsWith("categories") ? {categories:[]} :
      {...local,tenant:{key:"tenant-a",name:"Tenant A"},mcp_connections:[]});
  };
  render(<MemoryRouter initialEntries={["/t/tenant-a/services"]}>
    <IntegrationsDirectory tenantKey="tenant-a" canManageMcps canEdit csrfToken="csrf" fetchImpl={fetcher} onManage={vi.fn()} />
  </MemoryRouter>);
  expect(screen.getByRole("button", { name: "Connect SIP" })).toBeVisible();
  fireEvent.click(await screen.findByRole("button",{name:"Manage Library"}));
  expect(screen.getByText("Password saved")).toBeInTheDocument();
  expect(document.body).toHaveAttribute("data-admin-editor-theme","dark");
  expect(screen.queryByLabelText("Password")).toBeNull();
  fireEvent.click(screen.getByRole("button",{name:"Edit credentials"}));
  expect(screen.getByLabelText("Password")).toHaveValue("");
  fireEvent.change(screen.getByLabelText("Connection name"), { target: { value: "Cancelled" } });
  fireEvent.change(screen.getByLabelText("Password"), { target: { value: "discarded" } });
  fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  const preview = within(screen.getByRole("dialog"));
  for (const value of ["Library", "pbx.example.test", "5061"]) {
    expect(preview.getByText(value)).toBeVisible();
  }
  expect(updates).toHaveLength(0);
  fireEvent.click(preview.getByRole("button", { name: "Edit credentials" }));
  expect(screen.getByLabelText("Connection name")).toHaveValue("Library");
  expect(screen.getByLabelText("Password")).toHaveValue("");
  fireEvent.click(screen.getByRole("button",{name:"Save changes"}));
  await waitFor(()=>expect(updates).toHaveLength(1));
  expect(updates[0]).toMatchObject({name:"Library", version:2, port:5061});
  expect(updates[0]).not.toHaveProperty("password");
});

it("creates a SIP account and refreshes the directory without displaying the submitted password", async () => {
  const account = { id: "account", name: "Returns", server: "pbx.example.test", port: 5061,
    username: "returns", extension: "0042", service: "asterisk_account", status: "registered", version: 1 };
  const create = vi.fn();
  const fetcher = async (url: RequestInfo | URL, init?: RequestInit) => {
    if (String(url) === "/api/tenants/tenant-a/sip-accounts") {
      if (init?.method === "POST") {
        create(JSON.parse(String(init.body)));
        return response({ account }, 201);
      }
      return response({ accounts: create.mock.calls.length ? [account] : [] });
    }
    return response(String(url).endsWith("categories") ? { categories: [] } :
      { ...local, tenant: { key: "tenant-a", name: "Tenant A" }, mcp_connections: [] });
  };
  render(<MemoryRouter initialEntries={["/t/tenant-a/services"]}>
    <IntegrationsDirectory tenantKey="tenant-a" canManageMcps canEdit csrfToken="csrf" fetchImpl={fetcher} onManage={vi.fn()} />
  </MemoryRouter>);
  fireEvent.click(screen.getByRole("button", { name: "Connect SIP" }));
  const form = within(screen.getByRole("dialog", { name: "Connect SIP" }));
  for (const [label, value] of Object.entries({
    "Connection name": account.name, "SIP server": account.server, "SIP username": account.username,
    Password: "sample-input", Extension: account.extension,
  })) {
    fireEvent.change(form.getByLabelText(label, { exact: false }), { target: { value } });
  }
  fireEvent.click(form.getByRole("button", { name: "Connect SIP" }));
  expect(await screen.findByRole("button", { name: "Manage Returns" })).toBeVisible();
  expect(create).toHaveBeenCalledWith(expect.objectContaining({ extension: "0042", password: "sample-input" }));
  expect(screen.getByText(/0042/)).toBeVisible();
  expect(document.body).not.toHaveTextContent("sample-input");
});

it.each([true, false])("projects SIP actions for editable=%s and protects accounts used by a flow", async editable => {
  const account = { id: "sip-one", name: "Library", server: "pbx.example.test", port: 5061,
    username: "2001", extension: "2001", version: 2, service: "asterisk_account", flows: 1, status: "registered" };
  const fetcher = async (url: RequestInfo | URL) => {
    if (String(url).includes("/sip-accounts")) return response({ accounts: [account] });
    return response(String(url).endsWith("categories") ? { categories: [] }
      : { ...local, tenant: { key: "tenant-a", name: "Tenant A" }, mcp_connections: [] });
  };
  render(<MemoryRouter initialEntries={["/t/tenant-a/services"]}>
    <IntegrationsDirectory tenantKey="tenant-a" canEdit={editable} csrfToken="csrf" fetchImpl={fetcher} onManage={vi.fn()} />
  </MemoryRouter>);
  const rows = within(await screen.findByRole("region", { name: "SIP accounts" }));
  expect(rows.getByText("registered")).toBeVisible();
  if (editable) {
    expect(rows.getByRole("button", { name: "Manage Library" })).toBeEnabled();
    expect(rows.getByRole("button", { name: "Remove Library" })).toBeDisabled();
  } else {
    expect(rows.queryByRole("button")).toBeNull();
    expect(screen.queryByRole("button", { name: "Connect SIP" })).toBeNull();
  }
});

it("shows one tenant breadcrumb and keeps the selected category in the results heading", async () => {
  const fetchImpl = async (input: RequestInfo | URL) => response(String(input).endsWith("/categories") ?
    { categories: [] } : { ...local, tenant: { key: "tenant-a", name: "Library" }, mcp_connections: [] });
  render(<MemoryRouter initialEntries={["/t/tenant-a/services/ai"]}>
    <IntegrationsDirectory tenantKey="tenant-a" fetchImpl={fetchImpl} onManage={vi.fn()} />
  </MemoryRouter>);
  expect(await screen.findByRole("heading", { name: "AI models" })).toBeVisible();
  const crumb = screen.getByRole("navigation", { name: "Breadcrumb" });
  expect(within(crumb).getByRole("link", { name: "Library" })).toHaveAttribute("href", "/t/tenant-a/dashboard");
  expect(crumb).toHaveTextContent("LibraryIntegrations");
  expect(screen.queryByRole("navigation", { name: "Integration breadcrumb" })).toBeNull();
});
