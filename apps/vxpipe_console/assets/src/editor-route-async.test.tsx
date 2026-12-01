import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { App } from "./test/ResourceApp";
import { modelCatalogFixture } from "./admin/modelCatalogFixtures";
import type { CatalogCapability } from "./admin/modelCatalog";
import { newCallSpec } from "./admin/callSpecEditor/seed";
import type { FlowCanvasProps } from "./admin/callSpecEditor/flow-canvas";

vi.mock("./admin/callSpecEditor/flow-canvas", () => ({ FlowCanvas: ({ onSelectNode }: FlowCanvasProps) => <div>Flow canvas<button onClick={() => onSelectNode("assistant")}>Select assistant</button></div> }));
afterEach(() => { cleanup(); window.history.replaceState({}, "", "/admin"); });

const source = { ...newCallSpec(modelCatalogFixture, { direction: "incoming" }).source, name: "Original" };
const stored = { call_spec_id: "1c94f0f7-05d5-4919-a7d5-01d7250e4caf", revision: 2, latest_revision: 2, published_revision: 1, source };
const reply = (body: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(body), { status }));

function hangingCatalogTransport() {
  return vi.fn((input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname === "/admin/api/session") return reply({
      user: { id: "owner", email: "owner@example.test", roleId: "admin", enabled: true, memberships: [] },
      role: { id: "admin", name: "Admin", description: "", kind: "admin", grants: [] },
    });
    if (url.pathname.endsWith("/call-spec-editor-lookups")) return reply({ credential_names: {}, telephony_services: [], mcp_integrations: [], tool_catalog: { tools: [], mcp_available: true } });
    if (url.pathname.includes("/providers")) return new Promise<Response>(() => {});
    if (init?.method === "POST" || init?.method === "PUT") return reply({ call_spec: stored }, 201);
    if (url.pathname.endsWith("/1c94f0f7-05d5-4919-a7d5-01d7250e4caf")) return reply({ call_spec: stored });
    if (url.pathname.endsWith("/call-specs")) return reply({ tenant: { key: "AAAAAAAAAAAAAAAA", name: "Demo" }, call_specs: [], pagination: { page: 1, page_size: 25, total: 0, total_pages: 0 } });
    return reply({}, 404);
  });
}

test("the editor renders the saved spec without waiting for any model catalog", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf");
  render(<App csrfToken="csrf" fetchImpl={hangingCatalogTransport()} />);
  expect(await screen.findByRole("button", { name: "Edit call spec name" })).toHaveTextContent("Original");
  expect(screen.queryByRole("combobox", { name: "Model" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Select assistant" }));
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Models" }), { button: 0, ctrlKey: false });
  expect(await screen.findByRole("status", { name: /loading models/i })).toBeInTheDocument();
});

test("the new-spec chooser renders without a model catalog and seeds once it arrives", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/new");
  const fetch = hangingCatalogTransport();
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  expect(await screen.findByRole("heading", { name: "New call spec" })).toBeVisible();
  fireEvent.click(screen.getByRole("radio", { name: /Incoming call/ }));
  expect(screen.getByRole("button", { name: "Create call spec" })).toBeDisabled();
  expect(screen.getByRole("status", { name: /loading language models/i })).toBeInTheDocument();
  expect(fetch.mock.calls.some(([url]) => String(url).includes("/providers?"))).toBe(true);
  await waitFor(() => expect(fetch.mock.calls.some(([url]) => String(url).includes("/providers?"))).toBe(true));
});

test("the saved editor loads each provider list and only the selected models before opening an inspector", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/" + stored.call_spec_id);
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
  await screen.findByRole("button", {name: "Edit call spec name"});
  const urls = () => fetch.mock.calls.map(([url]) => String(url));
  await waitFor(() => expect(urls().filter(url => url.includes("/models?"))).toEqual([
    expect.stringContaining("/providers/google/models?capability=model_inference"),
  ]));
  expect(urls().filter(url => url.includes("/providers?")).map(url => url.split("=")[1]).sort())
    .toEqual(["decisions", "model_inference", "speech_to_speech", "speech_to_text", "text_to_speech"]);
});
