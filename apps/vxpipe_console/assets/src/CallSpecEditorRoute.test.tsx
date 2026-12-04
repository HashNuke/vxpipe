import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { App } from "./test/ResourceApp";
import { modelCatalogFixture } from "./admin/modelCatalogFixtures";
import type { CatalogCapability } from "./admin/modelCatalog";
import { capabilityProviderName } from "./admin/setupCatalog";
import { newCallSpec } from "./admin/callSpecEditor/seed";
import type { FlowCanvasProps } from "./admin/callSpecEditor/flow-canvas";

vi.mock("./admin/callSpecEditor/flow-canvas", () => ({ FlowCanvas: ({ onSelectNode }: FlowCanvasProps) => <div>Flow canvas<button onClick={() => onSelectNode("assistant")}>Select assistant</button><button onClick={() => onSelectNode("$entry")}>Select entry</button></div> }));
afterEach(() => { cleanup(); window.history.replaceState({}, "", "/admin"); });
const source = { ...newCallSpec(modelCatalogFixture, { direction: "incoming" }).source, name: "Original" };
if (source.participants.assistant?.type === "agent") source.participants.assistant.prompt = "Handle appointment requests. Ask for the preferred date and time, confirm the caller’s details, and explain the next step clearly.";
const stored = { call_spec_id: "1c94f0f7-05d5-4919-a7d5-01d7250e4caf", revision: 2, latest_revision: 2, published_revision: 1, source };
const reply = (body: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(body), { status }));
function transport() {
  return vi.fn((input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname === "/admin/api/session") return reply({
      user: { id: "owner", email: "owner@example.test", roleId: "admin", enabled: true, memberships: [] },
      role: { id: "admin", name: "Admin", description: "", kind: "admin", grants: [] },
    });
    if (url.pathname.endsWith("/call-spec-editor-lookups")) return reply({ credential_names: {}, telephony_services: [], mcp_integrations: [], tool_catalog: { tools: [], mcp_available: true } });
    if (url.pathname.includes("/providers")) {
      const models = modelCatalogFixture[url.searchParams.get("capability") as CatalogCapability] ?? {};
      return url.pathname.endsWith("/models") ? reply({ models: models[url.pathname.split("/").at(-2)!] }) : reply({ providers: Object.keys(models).map((id) => ({ id, credential_available: true })) });
    }
    if (url.pathname.endsWith("/voice-summaries")) return reply({ summaries: {} });
    if (init?.method === "POST" || init?.method === "PUT") return reply({ call_spec: stored }, 201);
    if (url.pathname.endsWith("/1c94f0f7-05d5-4919-a7d5-01d7250e4caf")) return reply({ call_spec: stored });
    if (url.pathname.endsWith("/call-specs")) return reply({ tenant: { key: "AAAAAAAAAAAAAAAA", name: "Demo" }, call_specs: [], pagination: { page: 1, page_size: 25, total: 0, total_pages: 0 } });
    return reply({}, 404);
  });
}
const createIncoming = async () => {
  fireEvent.click(await screen.findByRole("radio", { name: "Incoming call" }));
  fireEvent.click(screen.getByRole("button", { name: "Create call spec" }));
};
const saveDraft = () => {
  fireEvent.keyDown(screen.getByRole("button", { name: "More actions" }), { key: "ArrowDown" });
  fireEvent.click(screen.getByRole("menuitem", { name: "Save as draft" }));
};
const rename = (value: string) => {
  fireEvent.click(screen.getByRole("button", { name: "Edit call spec name" }));
  fireEvent.change(screen.getByRole("textbox", { name: "Call spec name" }), { target: { value } });
  fireEvent.click(screen.getByRole("button", { name: "Save name" }));
};
const writeInitialPrompt = () => {
  fireEvent.click(screen.getByRole("button", { name: "Select assistant" }));
  fireEvent.change(screen.getByRole("textbox", { name: "Prompt" }), { target: { value: "Handle appointment requests. Ask for the preferred date and time, confirm the caller’s details, and explain the next step clearly." } });
};

test("new route creates a spec, replaces its URL without losing edits, and publishes saved identity", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/new");
  const fetch = transport(); render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await createIncoming();
  await screen.findByRole("button", { name: "Edit call spec name" }); rename("New draft");
  expect(screen.queryByLabelText(/public.?id|call spec id/i)).not.toBeInTheDocument();
  saveDraft();
  expect(fetch.mock.calls.some(([, init]) => init?.method === "POST")).toBe(false);
  writeInitialPrompt();
  saveDraft();
  await screen.findByText("Draft saved");
  const submitted = fetch.mock.calls.find(([, init]) => init?.method === "POST");
  expect(Object.keys(JSON.parse(String(submitted?.[1]?.body)))).toEqual(["source"]);
  await waitFor(() => expect(window.location.pathname).toBe("/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf"));
  expect(screen.getByRole("button", { name: "Edit call spec name" })).toHaveTextContent("New draft");
  fireEvent.click(screen.getByRole("button", { name: "Publish" }));
  await screen.findByText("Published");
  expect(fetch).toHaveBeenCalledWith("/api/tenants/AAAAAAAAAAAAAAAA/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf/revisions/2/publish", expect.objectContaining({ body: "{}" }));
});

test("Publish creates and publishes a new draft across URL replacement without reloading it", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/new");
  const fetch = transport(); render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await createIncoming();
  writeInitialPrompt();
  fireEvent.click(screen.getByRole("button", { name: "Publish" }));
  await screen.findByText("Published");
  expect(window.location.pathname).toBe("/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf");
  const writes = fetch.mock.calls.filter(([, init]) => init?.method === "POST");
  expect(writes).toHaveLength(2);
  expect(writes[0]![0]).toBe("/api/tenants/AAAAAAAAAAAAAAAA/call-specs");
  expect(writes[1]![0]).toBe("/api/tenants/AAAAAAAAAAAAAAAA/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf/revisions/2/publish");
  expect(fetch.mock.calls.filter(([url, init]) => String(url).endsWith("/1c94f0f7-05d5-4919-a7d5-01d7250e4caf") && (!init?.method || init.method === "GET"))).toHaveLength(0);
});

test("session expiry keeps the source and disables writes without navigating away", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf");
  const fetch = transport(); const expired = vi.fn(); render(<App csrfToken="csrf" fetchImpl={fetch} onSessionExpired={expired} />);
  await screen.findByRole("button", { name: "Edit call spec name" }); rename("Keep this draft");
  fetch.mockImplementation(() => reply({}, 401));
  saveDraft();
  await screen.findByText(/Your session expired/);
  expect(expired).not.toHaveBeenCalled();
  expect(screen.getByRole("button", { name: "Edit call spec name" })).toHaveTextContent("Keep this draft");
  fireEvent.keyDown(screen.getByRole("button", { name: "More actions" }), { key: "ArrowDown" });
  expect(screen.getByRole("menuitem", { name: "Save as draft" })).toHaveAttribute("aria-disabled", "true");
  fireEvent.keyDown(screen.getByRole("menu"), { key: "Escape" });
});

test("browser back and editor Back use a single discard confirmation", async () => {
  window.history.replaceState({}, "", "/t/AAAAAAAAAAAAAAAA/call-specs");
  window.history.pushState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf");
  render(<App csrfToken="csrf" fetchImpl={transport()} />);
  await screen.findByRole("button", { name: "Edit call spec name" }); rename("Unsaved");
  fireEvent.click(screen.getByRole("link", { name: "Back to call specs" }));
  fireEvent.click(screen.getByRole("button", { name: "Keep editing" }));
  expect(screen.getByRole("button", { name: "Edit call spec name" })).toHaveTextContent("Unsaved");
  fireEvent.click(screen.getByRole("link", { name: "Back to call specs" }));
  fireEvent.click(screen.getByRole("button", { name: "Leave page" }));
  await screen.findByText("No call specs yet");
  expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument();
});

test("explicit revisions are read-only and can open the latest editable revision", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf?revision=1");
  render(<App csrfToken="csrf" fetchImpl={transport()} />);
  await screen.findByText(/Viewing revision/);
  fireEvent.keyDown(screen.getByRole("button", { name: "More actions" }), { key: "ArrowDown" });
  expect(screen.getByRole("menuitem", { name: "Save as draft" })).toHaveAttribute("aria-disabled", "true");
  fireEvent.keyDown(screen.getByRole("menu"), { key: "Escape" });
  fireEvent.click(screen.getByRole("link", { name: "Continue editing latest revision" }));
  await waitFor(() => expect(screen.getByRole("button", { name: "More actions" })).toBeEnabled());
  expect(window.location.search).toBe("");
});

test("failed initial reads show Retry and unmount aborts requests", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf");
  const fetch = transport(); const good = fetch.getMockImplementation()!;
  fetch.mockImplementation((input, init) => String(input).endsWith("/1c94f0f7-05d5-4919-a7d5-01d7250e4caf") ? reply({}, 503) : good(input, init));
  const view = render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await screen.findByText("Call spec unavailable");
  fetch.mockImplementation(good); fireEvent.click(screen.getByRole("button", { name: "Retry" }));
  await screen.findByRole("button", { name: "Edit call spec name" });
  const signal = fetch.mock.calls.at(-1)?.[1]?.signal;
  act(() => view.unmount()); expect(signal?.aborted).toBe(true);
});

test("browser history back restores the editor until discard is confirmed", async () => {
  window.history.replaceState({}, "", "/t/AAAAAAAAAAAAAAAA/call-specs");
  render(<App csrfToken="csrf" fetchImpl={transport()} />);
  fireEvent.click(await screen.findByRole("link", { name: "New call spec" }));
  await createIncoming();
  await screen.findByRole("button", { name: "Edit call spec name" }); rename("Unsaved history");
  act(() => window.history.back());
  await screen.findByRole("alertdialog");
  fireEvent.click(screen.getByRole("button", { name: "Keep editing" }));
  expect(screen.getByRole("button", { name: "Edit call spec name" })).toHaveTextContent("Unsaved history");
  await waitFor(() => { expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument(); expect(window.location.pathname).toBe("/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/new"); });
  act(() => window.history.back());
  await screen.findByRole("alertdialog");
  fireEvent.click(screen.getByRole("button", { name: "Leave page" }));
  await screen.findByText("No call specs yet");
});

test("URL replacement after creation preserves changes made during the request", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/new");
  const fetch = transport(); const good = fetch.getMockImplementation()!;
  let complete!: (response: Response) => void;
  fetch.mockImplementation((input, init) => init?.method === "POST" ? new Promise((resolve) => { complete = resolve; }) : good(input, init));
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await createIncoming();
  await screen.findByRole("button", { name: "Edit call spec name" }); rename("Sent draft");
  writeInitialPrompt();
  fireEvent.click(screen.getByRole("button", { name: "Add agent" }));
  fireEvent.change(screen.getByRole("textbox", { name: "Prompt" }), { target: { value: "Review appointment requests. Confirm the customer’s details, check their preferred appointment time, and explain the next step clearly." } });
  saveDraft();
  fireEvent.change(screen.getByRole("textbox", { name: "Prompt" }), { target: { value: "Newer prompt: Review appointment requests carefully. Confirm the caller’s details and preferred date, then explain the next step clearly." } });
  await act(async () => complete(await reply({ call_spec: stored }, 201)));
  expect(await screen.findByText("Draft saved")).toBeVisible();
  expect(window.location.pathname).toBe("/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf");
  expect(screen.getByRole("textbox", { name: "Prompt" })).toHaveValue("Newer prompt: Review appointment requests carefully. Confirm the caller’s details and preferred date, then explain the next step clearly.");
  expect(screen.getByText("Unsaved changes")).toBeVisible();
  expect(screen.getByRole("button", { name: "Publish" })).toBeEnabled();
});

test("the list opens a saved spec by its server-generated public UUID", async () => {
  window.history.replaceState({}, "", "/t/AAAAAAAAAAAAAAAA/call-specs");
  const fetch = transport(); const good = fetch.getMockImplementation()!;
  fetch.mockImplementation((input, init) => {
    const path = new URL(String(input), "https://console.test").pathname;
    if (path.endsWith("/call-specs")) return reply({
      tenant: { key: "AAAAAAAAAAAAAAAA", name: "Demo" },
      call_specs: [{ id: stored.call_spec_id, name: "Existing API-authored spec", latest_revision: 2,
        published_revision: 1, call_count: 0, updated_at: "2026-10-08T00:00:00Z" }],
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    });
    if (path.endsWith("/call-specs/1c94f0f7-05d5-4919-a7d5-01d7250e4caf")) return reply({ call_spec: { ...stored, call_spec_id: stored.call_spec_id } });
    return good(input, init);
  });
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  fireEvent.click(await screen.findByRole("link", { name: "Existing API-authored spec" }));
  expect(await screen.findByRole("button", { name: "Edit call spec name" })).toHaveTextContent("Original");
  expect(screen.getByRole("button", { name: "v1 · Unpublished changes" })).toBeVisible();
});


test("new specs ask for direction before showing the editor", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/new");
  const fetch = transport(); render(<App csrfToken="csrf" fetchImpl={fetch} />);
  expect(await screen.findByRole("heading", { name: "New call spec" })).toBeVisible();
  expect(screen.queryByRole("button", { name: "More actions" })).not.toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Create call spec" })).toBeDisabled();
  fireEvent.click(screen.getByRole("radio", { name: /Incoming call/ }));
  fireEvent.click(screen.getByRole("button", { name: "Create call spec" }));
  expect(await screen.findByRole("button", { name: "More actions" })).toBeEnabled();
  expect(fetch.mock.calls.some(([, init]) => init?.method === "POST")).toBe(false);
});

test("outgoing creation requires a phone service and saves the chosen direction", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/new");
  const fetch = transport(); const good = fetch.getMockImplementation()!;
  fetch.mockImplementation((input, init) => String(input).endsWith("/call-spec-editor-lookups")
    ? reply({ credential_names: {}, telephony_services: [{ key: "office", name: "Office phone" }], mcp_integrations: [], tool_catalog: { tools: [], mcp_available: true } }) : good(input, init));
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  fireEvent.click(await screen.findByRole("radio", { name: /Outgoing call/ }));
  expect(screen.getByRole("button", { name: "Create call spec" })).toBeDisabled();
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Phone service" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Office phone" }));
  fireEvent.click(screen.getByRole("button", { name: "Create call spec" }));
  await screen.findByRole("button", { name: "More actions" }); writeInitialPrompt(); saveDraft();
  await screen.findByText("Draft saved");
  const submitted = fetch.mock.calls.find(([, init]) => init?.method === "POST");
  const saved = JSON.parse(String(submitted?.[1]?.body)).source;
  expect(saved.incoming_call).toBeUndefined();
  expect(saved.outgoing_call).toEqual({ callee: "caller", handled_by: "assistant" });
  expect(saved.participants.caller.connection).toEqual({ service: "office", mode: "dial", admission: "start_call" });
});

test("outgoing creation explains missing phone services and can be cancelled", async () => {
  window.history.replaceState({}, "", "/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/new");
  render(<App csrfToken="csrf" fetchImpl={transport()} />);
  fireEvent.click(await screen.findByRole("radio", { name: /Outgoing call/ }));
  expect(screen.getByRole("button", { name: "Create call spec" })).toBeDisabled();
  expect(screen.getByRole("link", { name: "Configure a phone service" })).toHaveAttribute("href", "/admin/tenants/AAAAAAAAAAAAAAAA/services");
  fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  expect(await screen.findByText("No call specs yet")).toBeVisible();
});


test.each([
  { site: "defaults", tenant: true, sts: false, zenmux: true },
  { site: "entry", tenant: false, sts: false },
  { site: "defaults", tenant: false, sts: false },
  { site: "participant", tenant: false, sts: false },
  { site: "entry", tenant: true, sts: false },
  { site: "defaults", tenant: true, sts: true },
  { site: "participant", tenant: true, sts: true },
])("production voice client round-trips $site (tenant=$tenant, sts=$sts) through dirty Publish and reload", async ({ site, tenant, sts, zenmux = false }) => {
  window.history.replaceState({}, "", `/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/${stored.call_spec_id}`);
  const capability = sts ? "speech_to_speech" : "text_to_speech";
  const zenmuxModel = "google/gemini-3.1-flash-tts-preview";
  const chosenId = zenmux ? "Puck" : "chosen-voice";
  const chosenName = zenmux ? "Puck" : "Chosen voice";
  const selection = zenmux ? { provider: "zenmux", model: zenmuxModel, credential_name: "office", options: {voice: "stale-preset"} } : { provider: "elevenlabs", model: sts ? "eleven_realtime_v1_mini" : "eleven_flash_v2_5", credential_name: "office", options: { voice: "saved-voice", ...(sts ? { turn_control: "provider" } : { sample_rate: 24000 }) } };
  const initial = structuredClone(source);
  if (sts) {
    delete initial.defaults!.capabilities!.model_inference;
    delete initial.defaults!.capabilities!.text_to_speech;
    initial.defaults!.capabilities!.speech_to_speech = selection;
  } else initial.defaults!.capabilities!.text_to_speech = selection;
  if (!sts) initial.opening_audio = { type: "text", text: "Welcome" };
  let persisted = { ...stored, source: initial };
  const fetch = transport(); const good = fetch.getMockImplementation()!;
  fetch.mockImplementation((input, init) => {
    const url = new URL(String(input), "https://console.test");
    if (tenant && url.pathname === "/admin/api/session") return reply({
      user: { id: "author", email: "author@example.test", roleId: "author", enabled: true, memberships: [{ tenantId: "AAAAAAAAAAAAAAAA", access: "read_write" }] },
      role: { id: "author", name: "Author", kind: null, grants: ["call_specs.read", "call_specs.write"].map(permission => ({ permission, scope: "assigned_tenants" })) },
    });
    if (url.pathname.endsWith("/voice-summaries")) {
      expect(url.searchParams.get("revision")).toBe(String(persisted.revision));
      const current = persisted.source.defaults!.capabilities![capability]!;
      const participant = persisted.source.participants.assistant!.capabilities?.[capability] ?? current;
      function summary(value: typeof current) {
        const id = value.options?.voice;
        if (zenmux && id !== chosenId) return null;
        return {id, provider: value.provider, credential_name: value.credential_name,
          name: id === chosenId ? chosenName : "Original voice", attributes: []};
      }
      return reply({summaries: {
        [JSON.stringify([capability])]: summary(current),
        [JSON.stringify(["assistant", capability])]: summary(participant),
        ...(sts ? {} : {[JSON.stringify(["opening_audio"])]: summary(current)}),
      }});
    }
    if (url.pathname.includes("/voices")) {
      if (zenmux) {
        expect(url.pathname).toContain("/providers/zenmux/voices");
        expect(url.searchParams.get("model")).toBe(zenmuxModel);
        expect(url.search).toContain("google%2Fgemini-3.1-flash-tts-preview");
      }
      expect(url.searchParams.get("credential_name")).toBe("office");
      expect(url.searchParams.get("capability")).toBe(capability);
      if (url.pathname.endsWith("/descriptor")) return reply({ providerName: zenmux ? "ZenMux" : "ElevenLabs", modelName: zenmux ? "Gemini 3.1 Flash TTS Preview" : "Flash", search: true, filters: [] });
      const voice = { id: chosenId, name: chosenName, attributes: [] };
      if (url.pathname.endsWith("/voices")) return reply({ voices: [voice], nextCursor: null });
      throw new Error("Saved fields use the call-spec summary endpoint");
    }
    if (init?.method === "PUT") {
      persisted = { ...persisted, revision: 3, latest_revision: 3, source: JSON.parse(String(init.body)).source };
      return reply({ call_spec: persisted });
    }
    if (init?.method === "POST") return reply({ call_spec: { ...persisted, published_revision: 3 } });
    if (url.pathname.endsWith(`/${stored.call_spec_id}`)) return reply({ call_spec: persisted });
    return good(input, init);
  });
  const navigateSite = async () => {
    await screen.findByRole("button", { name: "Edit call spec name" });
    if (site === "entry") {
      fireEvent.click(screen.getByRole("button", { name: "Select entry" }));
      expect(screen.getByRole("tab", { name: "Connection" })).toHaveAttribute("aria-selected", "true");
      expect(screen.getByRole("textbox", { name: "Opening message" })).toHaveValue("Welcome");
      expect(screen.queryByRole("button", { name: /^Voice:/ })).not.toBeInTheDocument();
    }
    if (site === "participant") fireEvent.click(screen.getByRole("button", { name: "Select assistant" }));
    fireEvent.mouseDown(screen.getByRole("tab", { name: "Models" }), { button: 0, ctrlKey: false });
  };
  const view = render(<App csrfToken="csrf" fetchImpl={fetch} />); await navigateSite();
  if (site === "participant") {
    expect(await screen.findByRole("button", { name: "Voice: Original voice" })).toBeDisabled();
    const type = screen.getByRole("combobox", { name: "Model type" });
    fireEvent.keyDown(type, { key: "ArrowDown" });
    fireEvent.click(await screen.findByRole("option", { name: sts ? "Speech-to-Speech" : "LLM + Text-to-Speech" }));
  }
  expect(fetch.mock.calls.some(([path]) => /\/voices\?/.test(String(path)))).toBe(false);
  if (zenmux) expect(await screen.findByText(/Choose another voice from this catalog/)).toBeVisible();
  fireEvent.click(await screen.findByRole("button", { name: zenmux ? "Voice: Voice name unavailable" : "Voice: Original voice" }));
  fireEvent.click(await screen.findByRole("radio", { name: zenmux ? "Puck" : /Chosen voice/ }));
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
  expect(screen.getByRole("button", { name: "Publish" })).toBeEnabled();
  const catalogsBeforePublish = fetch.mock.calls.filter(([path]) => /\/voices\?/.test(String(path))).length;
  fireEvent.click(screen.getByRole("button", { name: "Publish" }));
  await screen.findByText("Published");
  if (!sts) expect(persisted.source.opening_audio).toEqual({ type: "text", text: "Welcome" });
  const selected = site === "participant" ? persisted.source.participants.assistant!.capabilities![capability] : persisted.source.defaults!.capabilities![capability];
  expect(selected).toEqual({ ...selection, options: { ...selection.options, voice: chosenId } });
  expect(fetch.mock.calls.filter(([path]) => /\/voices\?/.test(String(path)))).toHaveLength(catalogsBeforePublish);
  view.unmount(); render(<App csrfToken="csrf" fetchImpl={fetch} />); await navigateSite();
  expect(await screen.findByRole("button", { name: "Voice: " + chosenName })).toBeVisible();
  expect(fetch.mock.calls.filter(([url]) => String(url).includes("/voice-summaries?"))).toHaveLength(2);
});

const inlineVoice = { id: "inline-voice", name: "Inline voice", provider: "elevenlabs", credential_name: "office", attributes: [] };
const inlineVoiceSource = structuredClone(source);
inlineVoiceSource.defaults!.capabilities!.text_to_speech = {
  provider: "elevenlabs", model: "eleven_flash_v2_5", credential_name: "office", options: { voice: inlineVoice.id, sample_rate: 24000 },
};

function openModels() {
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Models" }), { button: 0, ctrlKey: false });
}

function expectAuthoringBlocked() {
  expect(screen.getByRole("button", { name: "Publish" })).toBeDisabled();
  fireEvent.keyDown(screen.getByRole("button", { name: "More actions" }), { key: "ArrowDown" });
  expect(screen.getByRole("menuitem", { name: "Save as draft" })).toHaveAttribute("aria-disabled", "true");
  fireEvent.keyDown(screen.getByRole("menu"), { key: "Escape" });
}

test("guardrails block Save and Publish until a call-level Decisions model is selected", async () => {
  window.history.replaceState({}, "", `/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/${stored.call_spec_id}`);
  const savedSource = structuredClone(source);
  const agent = savedSource.participants.assistant!;
  if (agent.type !== "agent") throw new Error("Missing agent fixture");
  agent.guardrails = { before_turn: [{ question: "Can the agent respond?", required_answer: "yes" }] };
  const fetch = transport(); const standard = fetch.getMockImplementation()!;
  fetch.mockImplementation((input, init) => String(input).endsWith(`/${stored.call_spec_id}`)
    ? reply({ call_spec: { ...stored, source: savedSource } }) : standard(input, init));
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await screen.findByRole("button", { name: "Edit call spec name" });
  expectAuthoringBlocked();
  openModels();
  const decisions = within(screen.getByRole("region", { name: "Decisions" }));
  expect(await decisions.findByText("Choose a Decisions model for guardrails before saving or publishing.")).toBeVisible();
  fireEvent.keyDown(decisions.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "TypeSafe" }));
  await waitFor(() => expect(screen.getByRole("button", { name: "Publish" })).toBeEnabled());
});

test("switching TTS models clears the selected voice and blocks both write actions", async () => {
  window.history.replaceState({}, "", `/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/${stored.call_spec_id}`);
  const fetch = transport(); const standard = fetch.getMockImplementation()!;
  const original = modelCatalogFixture.text_to_speech!.elevenlabs![0]!;
  const other = { ...original, id: "another-tts-model", name: "Another TTS model", default: false };
  fetch.mockImplementation((input, init) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/providers/elevenlabs/models") && url.searchParams.get("capability") === "text_to_speech") {
      return reply({ models: [original, other] });
    }
    if (url.pathname.endsWith(`/${stored.call_spec_id}`)) {
      return reply({ call_spec: { ...stored, source: inlineVoiceSource, voice_summaries: {
        defaults: { text_to_speech: inlineVoice }, participants: {},
      } } });
    }
    return standard(input, init);
  });
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await screen.findByRole("button", { name: "Edit call spec name" });
  openModels();
  const voice = await screen.findByRole("button", { name: "Voice: Inline voice" });
  const model = within(voice.closest("fieldset")!).getByRole("combobox", { name: "Model" });
  fireEvent.keyDown(model, { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: `${original.name} (selected)` }));
  expect(screen.getByRole("button", { name: "Voice: Inline voice" })).toBeVisible();
  fireEvent.keyDown(model, { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: other.name }));
  expect(await screen.findByRole("button", { name: "Voice: Choose a voice" })).toBeVisible();
  expectAuthoringBlocked();
  fireEvent.click(screen.getByRole("button", { name: "Select assistant" }));
  expectAuthoringBlocked();
  expect(fetch.mock.calls.some(([, init]) => init?.method === "PUT" || init?.method === "POST")).toBe(false);
});

const ttsProviders = Object.entries(modelCatalogFixture.text_to_speech ?? {}).map(([provider, models]) => ({
  provider, label: capabilityProviderName(provider), model: models.find(model => model.default)!,
}));

test.each(ttsProviders)("switching a saved spec to $label respects that model’s voice picker", async ({ label, provider, model }) => {
  window.history.replaceState({}, "", `/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/${stored.call_spec_id}`);
  const cachedVoice = provider === inlineVoice.provider
    ? { id: "Kore", name: "Inline voice", provider: "google", credential_name: "office", attributes: [] } : inlineVoice;
  const savedSource = structuredClone(inlineVoiceSource);
  savedSource.defaults!.capabilities!.text_to_speech = {
    provider: cachedVoice.provider, model: provider === inlineVoice.provider ? "gemini-3.1-flash-tts-preview" : "eleven_flash_v2_5",
    credential_name: "office", options: { voice: cachedVoice.id },
  };
  const name = `${label} catalog voice`;
  const voiceId = model.voices?.type === "free_text" ? model.voices.default : model.voices?.values[0]?.id;
  const fetch = transport(); const standard = fetch.getMockImplementation()!;
  fetch.mockImplementation((input, init) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith(`/${stored.call_spec_id}`)) {
      return reply({ call_spec: { ...stored, source: savedSource, voice_summaries: {
        defaults: { text_to_speech: cachedVoice }, participants: {},
      } } });
    }
    if (url.pathname.endsWith(`/providers/${provider}/voices/descriptor`)) {
      return reply({ providerName: label, modelName: model.name, search: true, filters: [] });
    }
    if (url.pathname.endsWith(`/providers/${provider}/voices`)) {
      expect(url.searchParams.get("model")).toBe(model.id);
      expect(url.searchParams.get("capability")).toBe("text_to_speech");
      return reply({ voices: [{ id: voiceId, name, attributes: [] }], nextCursor: null });
    }
    return standard(input, init);
  });
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await screen.findByRole("button", { name: "Edit call spec name" });
  openModels();
  const voice = await screen.findByRole("button", { name: "Voice: Inline voice" });
  const fields = within(voice.closest("fieldset")!);
  fireEvent.keyDown(fields.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: label }));
  await waitFor(() => expect(fields.getByRole("combobox", { name: "Model" })).toHaveTextContent(model.name));
  if (!model.voices) {
    expect(fields.queryByRole("button", { name: /^Voice:/ })).not.toBeInTheDocument();
    expect(fetch.mock.calls.some(([url]) => /\/voices(?:[/?]|$)/.test(String(url)))).toBe(false);
    return;
  }
  const choose = await screen.findByRole("button", { name: "Voice: Choose a voice" });
  expectAuthoringBlocked();
  expect(fetch.mock.calls.some(([url]) => /\/voices(?:[/?]|$)/.test(String(url)))).toBe(false);
  fireEvent.click(choose);
  const row = await screen.findByRole("radio", { name: `${name} · ${voiceId}` });
  expect(row).not.toBeChecked();
  fireEvent.click(row);
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
  expect(await screen.findByRole("button", { name: `Voice: ${name}` })).toBeVisible();
  expect(screen.getByRole("button", { name: "Publish" })).toBeEnabled();
  expect(fetch.mock.calls.some(([url]) => String(url).includes(`/voices/${voiceId}?`))).toBe(false);
});

test.each(["selected", "unselected", "no TTS"] as const)("a complete inline projection skips the summary batch with %s", async (selection) => {
  window.history.replaceState({}, "", `/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/${stored.call_spec_id}`);
  const savedSource = selection === "no TTS" ? source : structuredClone(inlineVoiceSource);
  if (selection === "unselected") delete savedSource.defaults!.capabilities!.text_to_speech!.options!.voice;
  const fetch = transport(); const standard = fetch.getMockImplementation()!;
  fetch.mockImplementation((input, init) => {
    if (String(input).endsWith(`/${stored.call_spec_id}`) && init?.method !== "PUT") {
      const voices = selection === "no TTS" ? {} : { text_to_speech: inlineVoice };
      return reply({ call_spec: { ...stored, source: savedSource,
        voice_summaries: { defaults: voices, participants: selection === "no TTS" ? {} : { assistant: voices } } } });
    }
    return standard(input, init);
  });
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await screen.findByRole("button", { name: "Edit call spec name" });
  if (selection === "unselected") {
    openModels();
    expect(await screen.findByRole("button", { name: "Voice: Choose a voice" })).toBeVisible();
    expect(fetch.mock.calls.some(([url]) => /\/voices(?:[/?]|$)/.test(String(url)))).toBe(false);
  }
  if (selection === "selected") {
    openModels();
    expect(await screen.findByRole("button", { name: "Voice: Inline voice" })).toBeVisible();
    rename("Renamed spec");
    saveDraft();
    await screen.findByText("Draft saved");
    const save = fetch.mock.calls.find(([, init]) => init?.method === "PUT")?.[1];
    expect(JSON.parse(String(save?.body))).toEqual({ source: { ...inlineVoiceSource, name: "Renamed spec" } });
  }
  expect(fetch.mock.calls.filter(([url]) => String(url).includes("/voice-summaries?"))).toHaveLength(0);
});

test("a partial inline projection renders hits during fallback and retries only unresolved fields", async () => {
  window.history.replaceState({}, "", `/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/${stored.call_spec_id}?revision=2`);
  const fetch = transport(); const standard = fetch.getMockImplementation()!;
  let settle: (response: Response) => void = () => { throw new Error("No pending fallback"); };
  const batches: string[] = [];
  fetch.mockImplementation((input, init) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/voice-summaries")) {
      batches.push(url.search);
      return new Promise((resolve) => { settle = resolve; });
    }
    if (url.pathname.endsWith(`/${stored.call_spec_id}`)) {
      return reply({ call_spec: { ...stored, source: inlineVoiceSource,
        voice_summaries: { defaults: { text_to_speech: inlineVoice }, participants: { assistant: { text_to_speech: null } } } } });
    }
    return standard(input, init);
  });
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await screen.findByRole("button", { name: "Edit call spec name" });
  openModels();
  expect(await screen.findByRole("button", { name: "Voice: Inline voice" })).toBeVisible();
  expect(batches).toEqual(["?revision=2"]);
  fireEvent.click(screen.getByRole("button", { name: "Select assistant" }));
  openModels();
  expect(await screen.findByRole("button", { name: "Voice: Loading voice details…" })).toBeVisible();
  await act(async () => settle(new Response(null, { status: 503 })));
  expect(screen.getByRole("button", { name: "Retry voice summaries" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Call settings" }));
  openModels();
  expect(screen.getByRole("button", { name: "Voice: Inline voice" })).toBeVisible();
  expect(screen.queryByRole("button", { name: "Retry voice summaries" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Select assistant" }));
  openModels();
  fireEvent.click(screen.getByRole("button", { name: "Retry voice summaries" }));
  expect(batches).toEqual(["?revision=2", "?revision=2"]);
  await act(async () => settle(new Response(JSON.stringify({ summaries: {
    '["assistant","text_to_speech"]': { ...inlineVoice, name: "Resolved voice" },
    '["text_to_speech"]': { ...inlineVoice, name: "Unexpected replacement" },
  } }))));
  expect(await screen.findByRole("button", { name: "Voice: Resolved voice" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Call settings" }));
  openModels();
  expect(screen.getByRole("button", { name: "Voice: Inline voice" })).toBeVisible();
});

test("renaming a participant while its summary is pending preserves its opened field identity", async () => {
  window.history.replaceState({}, "", `/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/${stored.call_spec_id}`);
  const fetch = transport(); const standard = fetch.getMockImplementation()!;
  let settle: (response: Response) => void = () => { throw new Error("No pending fallback"); };
  fetch.mockImplementation((input, init) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/voice-summaries")) return new Promise((resolve) => { settle = resolve; });
    if (url.pathname.endsWith(`/${stored.call_spec_id}`)) {
      return reply({ call_spec: { ...stored, source: inlineVoiceSource,
        voice_summaries: { defaults: { text_to_speech: inlineVoice }, participants: { assistant: { text_to_speech: null } } } } });
    }
    return standard(input, init);
  });
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await screen.findByRole("button", { name: "Edit call spec name" });
  fireEvent.click(screen.getByRole("button", { name: "Select assistant" }));
  const key = screen.getByRole("textbox", { name: "Participant key" });
  fireEvent.change(key, { target: { value: "receptionist" } });
  fireEvent.blur(key);
  expect(screen.getByRole("textbox", { name: "Participant key" })).toHaveValue("receptionist");
  openModels();
  expect(await screen.findByRole("button", { name: "Voice: Loading voice details…" })).toBeVisible();
  await act(async () => settle(new Response(JSON.stringify({ summaries: {
    '["assistant","text_to_speech"]': { ...inlineVoice, name: "Original participant voice" },
  } }))));
  expect(await screen.findByRole("button", { name: "Voice: Original participant voice" })).toBeVisible();
  expect(fetch.mock.calls.filter(([url]) => String(url).includes("/voice-summaries?"))).toHaveLength(1);
});

test("confirmed reload replaces the opened projection and aborts its pending fallback", async () => {
  window.history.replaceState({}, "", `/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/${stored.call_spec_id}`);
  const fetch = transport(); const standard = fetch.getMockImplementation()!;
  let settle: (response: Response) => void = () => { throw new Error("No pending fallback"); };
  const picked = { ...inlineVoice, id: "picked-voice", name: "Picked voice from discarded draft" };
  const reloadedSource = structuredClone(inlineVoiceSource);
  reloadedSource.defaults!.capabilities!.text_to_speech!.options!.voice = picked.id;
  let reads = 0;
  let batchSignal: AbortSignal | undefined;
  fetch.mockImplementation((input, init) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/voice-summaries")) {
      batchSignal = init?.signal ?? undefined;
      return new Promise((resolve) => { settle = resolve; });
    }
    if (url.pathname.endsWith("/voices/descriptor")) return reply({
      providerName: "ElevenLabs", modelName: "Flash", search: true, filters: [],
    });
    if (url.pathname.endsWith("/voices")) return reply({
      voices: [picked], nextCursor: null,
    });
    if (init?.method === "PUT") return reply({ error: { code: "revision_conflict" } }, 409);
    if (url.pathname.endsWith(`/${stored.call_spec_id}`)) {
      const current = ++reads === 2;
      const voice = current ? { ...picked, name: "Reloaded voice" } : null;
      return reply({ call_spec: { ...stored, revision: current ? 3 : 2, latest_revision: current ? 3 : 2, source: current ? reloadedSource : inlineVoiceSource,
        voice_summaries: { defaults: { text_to_speech: voice }, participants: { assistant: { text_to_speech: voice } } } } });
    }
    return standard(input, init);
  });
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await screen.findByRole("button", { name: "Edit call spec name" });
  openModels();
  fireEvent.click(await screen.findByRole("button", { name: "Voice: Loading voice details…" }));
  fireEvent.click(await screen.findByRole("radio", { name: /Picked voice from discarded draft/ }));
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
  expect(await screen.findByRole("button", { name: "Voice: Picked voice from discarded draft" })).toBeVisible();
  rename("Stale draft");
  saveDraft();
  fireEvent.click(await screen.findByRole("button", { name: "Reload" }));
  fireEvent.click(screen.getByRole("button", { name: "Reload latest revision" }));
  await waitFor(() => expect(batchSignal?.aborted).toBe(true));
  openModels();
  expect(await screen.findByRole("button", { name: "Voice: Reloaded voice" })).toBeVisible();
  await act(async () => settle(new Response(JSON.stringify({ summaries: {
    '["text_to_speech"]': { ...inlineVoice, name: "Previous revision voice" },
  } }))));
  expect(screen.getByRole("button", { name: "Voice: Reloaded voice" })).toBeVisible();
  expect(screen.queryByRole("button", { name: "Voice: Previous revision voice" })).not.toBeInTheDocument();
  expect(fetch.mock.calls.filter(([url]) => String(url).includes("/voice-summaries?"))).toHaveLength(1);
});

test("an invalid inline projection falls back once and a null batch result ends loading", async () => {
  window.history.replaceState({}, "", `/admin/tenants/AAAAAAAAAAAAAAAA/call-specs/${stored.call_spec_id}`);
  const fetch = transport(); const standard = fetch.getMockImplementation()!;
  fetch.mockImplementation((input, init) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/voice-summaries")) return reply({ summaries: { '["text_to_speech"]': null } });
    if (url.pathname.endsWith(`/${stored.call_spec_id}`)) {
      return reply({ call_spec: { ...stored, source: inlineVoiceSource, voice_summaries: {
        defaults: { text_to_speech: { id: inlineVoice.id } }, participants: {},
      } } });
    }
    return standard(input, init);
  });
  render(<App csrfToken="csrf" fetchImpl={fetch} />);
  await screen.findByRole("button", { name: "Edit call spec name" });
  openModels();
  expect(await screen.findByRole("button", { name: "Voice: Voice name unavailable" })).toBeVisible();
  expect(screen.queryByRole("button", { name: "Retry voice summaries" })).not.toBeInTheDocument();
  expect(fetch.mock.calls.filter(([url]) => String(url).includes("/voice-summaries?"))).toHaveLength(1);
  expect(fetch.mock.calls.some(([url]) => String(url).includes("/voices/"))).toBe(false);
});
