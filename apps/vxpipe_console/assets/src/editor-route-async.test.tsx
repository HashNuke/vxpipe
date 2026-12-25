import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { App } from "./test/ResourceApp";
import { modelCatalogFixture } from "./admin/modelCatalogFixtures";
import { newFlow } from "./admin/flowEditor/seed";
import type { FlowCanvasProps } from "./admin/flowEditor/flow-canvas";

vi.mock("./admin/flowEditor/flow-canvas", () => ({ FlowCanvas: ({ document, onSelectNode }: FlowCanvasProps) => <div>Flow canvas<button onClick={() => onSelectNode(document.flowDefinition.incoming_call?.handled_by ?? null)}>Select assistant</button></div> }));
afterEach(() => { cleanup(); window.history.replaceState({}, "", "/admin"); });

const source = { ...newFlow(modelCatalogFixture, { direction: "incoming" }).flowDefinition, name: "Original" };
const stored = { flow_id: "1c94f0f7-05d5-4919-a7d5-01d7250e4caf", revision: 2, latest_revision: 2, published_revision: 1, flow_definition: source };
const reply = (body: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(body), { status }));

function hangingCatalogTransport() {
  return vi.fn((input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname === "/admin/api/session") return reply({
      user: { id: "owner", email: "owner@example.test", roleId: "admin", enabled: true, memberships: [] },
      role: { id: "admin", name: "Admin", description: "", kind: "admin", grants: [] },
    });
    if (url.pathname.endsWith("/flow-editor-lookups")) return reply({ credential_names: {}, telephony_services: [], mcp_integrations: [], tool_catalog: { tools: [], mcp_available: true } });
    if (url.pathname.includes("/providers")) return new Promise<Response>(() => {});
    if (init?.method === "POST" || init?.method === "PUT") return reply({ flow: stored }, 201);
    if (url.pathname.endsWith("/1c94f0f7-05d5-4919-a7d5-01d7250e4caf")) return reply({ flow: stored });
    if (url.pathname.endsWith("/flows")) return reply({ tenant: { key: "AAAAAAAAAAAAAAAA", name: "Demo" }, flows: [], pagination: { page: 1, page_size: 25, total: 0, total_pages: 0 } });
    return reply({}, 404);
  });
}

test("the editor renders the saved flow without waiting for any model catalog", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/flows/1c94f0f7-05d5-4919-a7d5-01d7250e4caf");
  render(<App csrfToken="csrf" fetchImpl={hangingCatalogTransport()} />);
  expect(await screen.findByRole("button", { name: "Edit flow name" })).toHaveTextContent("Original");
  expect(screen.queryByRole("combobox", { name: "Model" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Select assistant" }));
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Models" }), { button: 0, ctrlKey: false });
  expect((await screen.findAllByRole("status", { name: /loading models/i })).length).toBeGreaterThanOrEqual(1);
});

test("a new draft opens after retrying an empty model catalog", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/flows/new");
  const fallback = hangingCatalogTransport();
  let configured = false;
  const fetch = (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/providers")) return reply({ providers: configured ? [{ id: "google", credential_available: true }] : [] });
    if (url.pathname.endsWith("/models")) return reply({ models: modelCatalogFixture.model_inference?.google });
    return fallback(input, init);
  };
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  expect(await screen.findByRole("heading", { name: "Model catalog unavailable" })).toBeVisible();
  configured = true;
  fireEvent.click(screen.getByRole("button", { name: "Retry" }));
  expect(await screen.findByRole("button", { name: "Edit flow name" })).toBeVisible();
});

test("the saved editor loads each provider list and only the selected models before opening an inspector", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/flows/" + stored.flow_id);
  const fallback = hangingCatalogTransport();
  const fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/providers")) return reply({providers: [
      {id: "google", credential_available: true}, {id: "openai", credential_available: true},
    ]});
    if (url.pathname.endsWith("/models")) return reply({models: []});
    return fallback(input, init);
  });
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await screen.findByRole("button", {name: "Edit flow name"});
  const urls = () => fetch.mock.calls.map(([url]) => String(url));
  await waitFor(() => expect(urls().filter(url => url.includes("/models?"))).toEqual([
    expect.stringContaining("/providers/google/models?capability=model_inference"),
  ]));
  expect(urls().filter(url => url.includes("/providers?")).map(url => url.split("=")[1]).sort())
    .toEqual(["decisions", "model_inference", "speech_to_speech", "speech_to_text", "text_to_speech"]);
});

test("a tenant with phones and no language model can start a staff-only draft", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/flows/new");
  const fallback = hangingCatalogTransport();
  const id = "e9cbb112-6351-4212-987a-9710d872a801";
  const fetch = (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/flow-editor-lookups")) return reply({
      credential_names: {}, telephony_services: [], mcp_integrations: [],
      asterisk_accounts: [{ id, service: "asterisk_" + id, name: "Library", extension: "2125" }],
      tool_catalog: { tools: [], mcp_available: true },
    });
    if (url.pathname.endsWith("/providers")) return reply({ providers: [] });
    return fallback(input, init);
  };
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  expect(await screen.findByRole("button", { name: "Edit flow name" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Select assistant" }));
  expect(await screen.findByRole("tab", { name: "Connection" })).toBeVisible();
});
