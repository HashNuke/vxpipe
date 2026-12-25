import { modelCatalogFixture } from "./admin/modelCatalogFixtures";
import {
  cleanup,
  fireEvent,
  render,
  screen,
  within,
} from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { App } from "./test/ResourceApp";

const tenant = {
  key: "AAAAAAAAAAAAAAAA",
  name: "Demo",
  created_at: "2026-09-19T01:00:00Z",
};
const binding = (provider: string, status = "connected", name = provider) => ({
  provider,
  name,
  source: "platform",
  status,
  credential_id: `${provider}-id`,
  platform_available: true,
  saved_fields: [],
  last_validated_at: null,
});
const providerCapabilities = {
  deepgram: ["credential", "stt", "tts"],
  google: ["credential", "llm"],
  telnyx: ["credential", "telephony"],
};

const response = (body: unknown, status = 200) =>
  Promise.resolve(new Response(JSON.stringify(body), { status }));

afterEach(() => {
  cleanup();
  window.history.replaceState({}, "", "/admin");
});

test("an unavailable optional service does not block progress", async () => {
  window.history.replaceState({}, "", "/admin/onboarding");
  const fetchImpl = vi.fn((url: RequestInfo | URL) =>
    url === "/api/onboarding/demo-tenant"
      ? response({ tenant })
      : response({
          tenant,
          model_catalog: modelCatalogFixture, provider_capabilities: providerCapabilities,
          bindings: [
            binding("google"),
            binding("deepgram"),
            binding("telnyx", "unavailable"),
          ],
        }),
  );
  render(<App csrfToken="csrf" fetchImpl={withSession(fetchImpl)} />);
  expect(await screen.findByRole("button", { name: "Go to dashboard" })).toBeEnabled();
  expect(
    within(screen.getByRole("list", { name: "Setup progress" })).getByText(
      "Connected",
    ),
  ).toBeVisible();
});

test("retries a failed effective directory read without treating it as empty setup", async () => {
  window.history.replaceState({}, "", "/admin/onboarding");
  let available = false;
  const fetchImpl = vi.fn((url: RequestInfo | URL) => {
    if (url === "/api/onboarding/demo-tenant")
      return response({ tenant });
    return available
      ? response({ tenant, bindings: [binding("google"), binding("deepgram")], model_catalog: modelCatalogFixture, provider_capabilities: providerCapabilities })
      : response({}, 503);
  });
  render(<App csrfToken="csrf" fetchImpl={withSession(fetchImpl)} />);
  expect(await screen.findByRole("alert")).toBeVisible();
  expect(
    screen.queryByRole("button", { name: "Create sample" }),
  ).not.toBeInTheDocument();
  available = true;
  fireEvent.click(screen.getByRole("button", { name: "Retry setup" }));
  expect(await screen.findByRole("button", { name: "Go to dashboard" })).toBeEnabled();
  expect(screen.queryByText("Inherited from platform")).not.toBeInTheDocument();
});

test("onboarding shows inherited services without sending users to the inventory", async () => {
  window.history.replaceState({}, "", "/admin/onboarding");
  const fetchImpl = vi.fn((url: RequestInfo | URL) => {
    if (url === "/api/onboarding/demo-tenant")
      return response({ tenant });
    if (String(url).endsWith("/service-bindings"))
      return response({
        tenant,
        model_catalog: modelCatalogFixture, provider_capabilities: providerCapabilities,
        bindings: [binding("google"), binding("deepgram")],
      });
    if (String(url).endsWith("/integrations/categories")) return response({ categories: [] });
    if (String(url).includes("/integrations?")) {
      const connections = [binding("google"), binding("deepgram")].map(item => ({ ...item, can_edit: true }));
      return response({ tenant, installation_version: "0.1.0", directory_status: "local", page: null, fallback_items: [], connections,
        local_items: connections.map(item => ({ id: `provider-${item.provider}`, kind: "provider",
          name: item.provider === "google" ? "Google AI Studio" : "Deepgram", connection: { provider_id: item.provider },
          can_connect: false, connections: [item] })) });
    }
    return response({}, 404);
  });
  render(<App csrfToken="csrf" fetchImpl={withSession(fetchImpl)} />);
  expect(await screen.findByRole("button", { name: "Go to dashboard" })).toBeEnabled();
  expect(screen.queryByText("Inherited from platform")).not.toBeInTheDocument();
  expect(
    screen.queryByRole("heading", { name: "Google AI Studio" }),
  ).not.toBeInTheDocument();
  expect(
    screen.queryByRole("heading", { name: "Deepgram" }),
  ).not.toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Review Google AI Studio" })).toHaveTextContent("LLM");
  expect(screen.queryByLabelText("API key")).not.toBeInTheDocument();
  expect(screen.queryByRole("button", { name: "Manage services" })).not.toBeInTheDocument();
});

test("a connected named binding can supply speech capabilities", async () => {
  window.history.replaceState({}, "", "/admin/onboarding");
  const fetchImpl = vi.fn((url: RequestInfo | URL) =>
    url === "/api/onboarding/demo-tenant"
      ? response({ tenant })
      : response({
          tenant,
          model_catalog: modelCatalogFixture, provider_capabilities: providerCapabilities,
          bindings: [
            binding("google"),
            binding("deepgram", "unavailable"),
            binding("deepgram", "connected", "another-speech"),
          ],
        }),
  );
  render(<App csrfToken="csrf" fetchImpl={withSession(fetchImpl)} />);
  await screen.findByRole("button", { name: "Review Deepgram · another-speech" });
  expect(screen.getByLabelText("Setup progress")).toHaveTextContent("Connected");
  expect(screen.queryByRole("button", { name: "Create sample" })).toBeNull();
});

const capabilityCases: [string, Record<string, string[]>, boolean][] = [
  ["three separate services", { deepseek: ["llm"], soniox: ["stt"], rime: ["tts"] }, true],
  ["one combined service", { mistral: ["llm", "stt", "tts"] }, true],
  ["speech pair and a language model", { soniox: ["stt", "tts"], deepseek: ["llm"] }, true],
  ["speech-to-speech alone", { elevenlabs: ["sts"] }, true],
  ["no language model", { soniox: ["stt"], rime: ["tts"] }, false],
  ["no recognition", { deepseek: ["llm"], rime: ["tts"] }, false],
  ["no synthesis", { deepseek: ["llm"], soniox: ["stt"] }, false],
];

test.each(capabilityCases)("voice service readiness with %s", async (_label, enabled, ready) => {
  window.history.replaceState({}, "", "/getting-started");
  const fetchImpl = vi.fn((url: RequestInfo | URL) => url === "/api/onboarding/demo-tenant" ? response({ tenant }) : response({
    tenant, model_catalog: modelCatalogFixture,
    bindings: Object.keys(enabled).map(provider => binding(provider)),
    provider_capabilities: Object.fromEntries(Object.entries(enabled).map(([id, capabilities]) => [id, ["credential", ...capabilities]])),
  }));
  render(<App csrfToken="csrf" fetchImpl={withSession(fetchImpl)} />);
  await screen.findByRole("button", { name: "Go to dashboard" });
  expect(screen.getByLabelText("Setup progress")).toHaveTextContent(ready ? "Connected" : "Next");
});

test("adds a missing onboarding service through its logo button", async () => {
  window.history.replaceState({}, "", "/admin/onboarding");
  let connected = false;
  const fetchImpl = vi.fn((url: RequestInfo | URL, init?: RequestInit) => {
    if (url === "/api/onboarding/demo-tenant") return response({ tenant });
    if (url === `/api/tenants/${tenant.key}/credentials` && init?.method === "POST") {
      expect(JSON.parse(String(init.body))).toEqual({ provider: "google", name: "google", values: { api_key: "example-google-key" } });
      connected = true;
      return response({}, 201);
    }
    return response({ tenant, bindings: connected ? [binding("deepgram"), binding("google")] : [binding("deepgram")],
      model_catalog: modelCatalogFixture, provider_capabilities: providerCapabilities });
  });
  render(<App csrfToken="csrf" fetchImpl={withSession(fetchImpl)} />);
  fireEvent.click(await screen.findByRole("button", { name: "Add Google AI Studio" }));
  fireEvent.change(await screen.findByLabelText("API key"), { target: { value: "example-google-key" } });
  fireEvent.click(within(screen.getByRole("dialog", { name: "Google AI Studio" })).getByRole("button", { name: "Save" }));
  expect(await screen.findByRole("button", { name: "Review Google AI Studio" })).toBeVisible();
  expect(screen.getByLabelText("Setup progress")).toHaveTextContent("Connected");
  expect(screen.queryByRole("button", { name: "Create sample" })).toBeNull();
});

function withSession(fetchImpl: (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>) {
  return (input: RequestInfo | URL, init?: RequestInit) => String(input) === "/admin/api/session"
    ? response({ user: { id: "owner", email: "owner@example.test", enabled: true, roleId: "super", memberships: [] }, role: { id: "super", name: "Superadmin", kind: "superadmin", grants: [], description: "" } })
    : fetchImpl(input, init);
}

test("uses the trusted MCP resource and allows skipping services and OAuth", async () => {
  window.history.replaceState({}, "", "/admin/onboarding");
  const fetchImpl = vi.fn((url: RequestInfo | URL) =>
    url === "/api/onboarding/demo-tenant"
      ? response({ tenant, mcp_endpoint: "https://install.example.com/mcp" })
      : response({ tenant, model_catalog: modelCatalogFixture, provider_capabilities: providerCapabilities, bindings: [binding("google"), binding("deepgram"), binding("telnyx", "unavailable")] }),
  );
  render(<App csrfToken="csrf" fetchImpl={withSession(fetchImpl)} />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect MCP" }));
  expect(screen.getByText("https://install.example.com/mcp")).toBeVisible();
  expect(screen.getByText(/Installing the skill grants no access/)).toBeVisible();
  expect(screen.getByRole("button", { name: "Go to dashboard" })).toBeEnabled();
  fireEvent.click(screen.getByRole("button", {name: /Services/}));
  expect(screen.queryByRole("button", {name: "Go to dashboard"})).toBeNull();
  fireEvent.click(screen.getByRole("button", {name: /Platform MCP/}));
  expect(screen.getByRole("tab", { name: "Codex" })).toBeVisible();
  expect(fetchImpl.mock.calls.map(([url]) => url)).not.toContain("/mcp");
});

test.each(["https://[::1]:4000/mcp+v1", "http://[::1]:4000/mcp"])("quotes the shell argument for %s", async endpoint => {
  window.history.replaceState({}, "", "/admin/onboarding");
  const fetchImpl = vi.fn((url: RequestInfo | URL) =>
    url === "/api/onboarding/demo-tenant" ? response({ tenant, mcp_endpoint: endpoint }) :
      response({ tenant, model_catalog: modelCatalogFixture, provider_capabilities: {}, bindings: [] }));
  render(<App csrfToken="csrf" fetchImpl={withSession(fetchImpl)} />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect MCP" }));
  expect(screen.getByText(endpoint)).toBeVisible();
  fireEvent.mouseDown(screen.getByRole("tab", {name: "Codex"}), {button: 0});
  expect(screen.getByRole("tabpanel")).toHaveTextContent(`--url '${endpoint}'`);
});
