import { addParticipantWithDefaults } from "./participants";
import { expect, test, vi } from "vitest";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { createModelCatalogClient } from "./model-catalog-client";
import { editorFixture } from "./editorFixtures";
import { createEditorApi } from "./editor-api";
import { validateSource } from "./validation";

const reply = (value: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(value), { status }));
const stored = { flow_id: "hello", revision: 2, latest_revision: 3, published_revision: 1, flow_definition: editorFixture.flowDefinition };

test("reads immutable source and historical metadata with scoped, abortable requests", async () => {
  const fetch = vi.fn(() => reply({ flow: stored }));
  const api = createEditorApi("tenant / one", "csrf", fetch);
  const signal = new AbortController().signal;
  const snapshot = await api.read("hello", signal, 2);
  expect(snapshot.document.flowDefinition).toEqual(editorFixture.flowDefinition);
  expect(snapshot.document.readOnly).toBe(true);
  expect(snapshot.saved).toEqual({ flowId: "hello", revision: 2, publishedRevision: 1 });
  expect(fetch).toHaveBeenCalledWith("/api/tenants/tenant%20%2F%20one/flows/hello?revision=2", expect.objectContaining({ signal, credentials: "same-origin", cache: "no-store" }));
});

test("allocates above historical refs without adding a watermark on open", async () => {
  const api = createEditorApi("tenant", "csrf", vi.fn(() => reply({ flow: { ...stored, participant_key_floor: 7 } })));
  const { document } = await api.read("hello", new AbortController().signal);
  expect(document.flowDefinition).toEqual(editorFixture.flowDefinition);
  expect(addParticipantWithDefaults(document, "agent").key).toBe("p8");
});

test("create, append and publish use exact bodies and CSRF; failures retain field paths", async () => {
  const fetch = vi.fn(() => reply({ flow: stored }, 201));
  const api = createEditorApi("tenant", "csrf", fetch);
  const signal = new AbortController().signal;
  const request = { id: 1, action: "save" as const, flowDefinition: editorFixture.flowDefinition };
  expect(await api.execute(request, signal)).toEqual({ status: 201, flowId: "hello", revision: 2 });
  expect(fetch).toHaveBeenLastCalledWith("/api/tenants/tenant/flows", expect.objectContaining({ method: "POST", headers: expect.objectContaining({ "x-csrf-token": "csrf" }), body: JSON.stringify({ flow_definition: editorFixture.flowDefinition, prompt_mentions_version: 1 }) }));
  await api.execute({ ...request, flowId: "hello" }, signal);
  expect(fetch).toHaveBeenLastCalledWith(expect.stringContaining("/flows/hello"), expect.objectContaining({ method: "PUT" }));
  await api.execute({ ...request, action: "publish", flowId: "hello", revision: 2 }, signal);
  expect(fetch).toHaveBeenLastCalledWith(expect.stringContaining("/hello/revisions/2/publish"), expect.objectContaining({ method: "POST", body: "{}" }));
  const error = { code: "invalid_flow", path: ["participants", "intake", "prompt"], reason: "required" };
  fetch.mockImplementation(() => reply({ error }, 422));
  expect(await api.execute(request, signal)).toEqual({ status: 422, error });
  fetch.mockImplementation(() => reply({}, 401));
  expect(await api.execute(request, signal)).toEqual({ status: 401 });
  fetch.mockImplementation(() => reply({ flow: { revision: 2 } }, 201));
  await expect(api.execute(request, signal)).rejects.toThrow();
});

test("a rejected publish decodes every draft issue while a save decodes its flow list", async () => {
  const missing = { code: "missing_model_selection", path: ["defaults", "capabilities", "text_to_speech"], reason: "agent requires text_to_speech." };
  const entry = { code: "missing_model_selection", path: ["participants", "__entry__", "opening"], reason: "__entry__ needs an opening voice." };
  const api = createEditorApi("tenant", "csrf", vi.fn(() => reply({ error: { code: "flow_not_publishable", path: missing.path, reason: missing.reason, validation_errors: [missing, entry, { code: 1 }] } }, 409)));
  const signal = new AbortController().signal;
  expect(await api.execute({ id: 1, action: "publish", flowDefinition: editorFixture.flowDefinition, flowId: "hello", revision: 2 }, signal)).toEqual({
    status: 409, error: { code: "flow_not_publishable", path: missing.path, reason: missing.reason, validationErrors: [missing, entry] },
  });
  const saved = createEditorApi("tenant", "csrf", vi.fn(() => reply({ flow: { ...stored, revision: 3, validation_errors: [missing, entry] } }, 201)));
  expect(await saved.execute({ id: 1, action: "save", flowDefinition: editorFixture.flowDefinition }, signal)).toEqual({ status: 201, flowId: "hello", revision: 3, validationErrors: [missing, entry] });
});

test("loads safe named lookups without live discovery", async () => {
  const fetch = vi.fn(() => reply({ credential_names: { google: ["primary"] }, telephony_services: [{ key: "phone", name: "phone" }], mcp_integrations: ["help"], mcp_integration_labels: { help: "Help desk" }, tool_catalog: { mcp_available: true, tools: [{ type: "platform", tool: "hangup", description: "End the call." }] } }));
  const api = createEditorApi("tenant", "csrf", fetch);
  const signal = new AbortController().signal;
  expect(await api.lookups(signal)).toEqual({ asteriskAccounts: [], credentialNames: { google: ["primary"] }, telephonyServices: [{ key: "phone", name: "phone" }], mcpIntegrations: ["help"], toolCatalog: { integrationLabels: { help: "Help desk" }, mcpAvailable: true, tools: [{ type: "platform", tool: "hangup", description: "End the call." }] } });
});

test("a no-op editor save preserves an API-authored integer enum beyond Number precision", async () => {
  const flowDefinition = {
    ...editorFixture.flowDefinition,
    call_variables: { sections: { ...editorFixture.flowDefinition.call_variables?.sections, account: { schema: {
      type: "object", properties: { external_id: { type: "integer", enum: ["EXACT_INTEGER"] } },
    } } } },
  };
  // Use the actual JSON spelling returned by the server, not an already rounded JS number.
  const response = JSON.stringify({ flow: { ...stored, flow_definition: flowDefinition } })
    .replace('"EXACT_INTEGER"', "9007199254740993");
  const fetch = vi.fn((_input: RequestInfo | URL, init?: RequestInit) =>
    init?.method === "PUT" ? reply({ flow: stored }, 201) : Promise.resolve(new Response(response)));
  const api = createEditorApi("tenant", "csrf", fetch);
  const signal = new AbortController().signal;
  const snapshot = await api.read("hello", signal);
  expect(validateSource(snapshot.document.flowDefinition)).toEqual([]);
  await api.execute({ id: 1, action: "save", flowId: "hello", flowDefinition: snapshot.document.flowDefinition }, signal);

  expect(fetch.mock.calls.at(-1)?.[1]?.body).toContain('"enum":[9007199254740993]');
});

test("phone inventory uses a scoped abortable request with server search, pagination and current-flow exclusion", async () => {
  const fetch = vi.fn(() => reply({ numbers: [{ id: "1", number: "+15550001000", name: "Office", available: false, assigned_to: ["Reception"] }], next_page: "next" }));
  const signal = new AbortController().signal;
  const result = await createEditorApi("tenant", "csrf", fetch).phoneNumbers("office / phone", "555", "page-token", signal, "current");
  expect(result).toEqual({ numbers: [{ id: "1", number: "+15550001000", name: "Office", available: false, assignedTo: ["Reception"] }], nextPage: "next" });
  expect(fetch).toHaveBeenCalledWith("/api/tenants/tenant/telephony-services/office%20%2F%20phone/numbers?search=555&page=page-token&flow_id=current", expect.objectContaining({ signal, credentials: "same-origin", cache: "no-store" }));
});

test("model choices exclude unconfigured or unavailable providers before fetching models", async () => {
  const fetch = vi.fn((input: RequestInfo | URL) => {
    const url = new URL(String(input), "https://console.test");
    const capability = url.searchParams.get("capability");
    if (url.pathname.endsWith("/models")) return reply({ models: modelCatalogFixture.text_to_speech!.elevenlabs });
    return reply({ providers: capability === "text_to_speech" ? [
      { id: "elevenlabs", credential_available: true }, { id: "cartesia", credential_available: false }, { id: "deepgram" },
    ] : [] });
  });
  const client = createModelCatalogClient("tenant", fetch);
  expect(await client.providers("text_to_speech")).toEqual([{id: "elevenlabs"}]);
  expect(await client.models("elevenlabs", "text_to_speech")).toEqual(modelCatalogFixture.text_to_speech!.elevenlabs);
  expect(fetch.mock.calls.filter(([path]) => String(path).includes("/models"))).toHaveLength(1);
});

test("reads and writes publication metadata independently from immutable revision IDs", async () => {
  const publication = { timezone: "Asia/Kolkata", version: 2, revision: 7, unpublished_changes: false, draft_saved_at: "2026-11-17T12:00:00Z",
    history: [{ version: 2, published_at: "2026-11-17T11:00:00Z" }] };
  const fetch = vi.fn(() => reply({ flow: { ...stored, revision: 9, latest_revision: 9, published_revision: 7, publication } }));
  const api = createEditorApi("tenant", "csrf", fetch);
  const signal = new AbortController().signal;
  const snapshot = await api.read("hello", signal);
  expect(snapshot.saved?.publication).toEqual({ timezone: "Asia/Kolkata", version: 2, revision: 7, unpublishedChanges: false, draftSavedAt: "2026-11-17T12:00:00Z",
    history: [{ version: 2, publishedAt: "2026-11-17T11:00:00Z" }] });
  const result = await api.execute({ id: 1, action: "publish", flowDefinition: snapshot.document.flowDefinition, flowId: "hello", revision: 9 }, signal);
  expect(result.revision).toBe(9);
  expect(result.publication).toEqual(snapshot.saved?.publication);
});

test("a previous-schema response is rejected on schema_version", async () => {
  const flowDefinition = { ...editorFixture.flowDefinition, schema_version: "20261004.01" };
  const api = createEditorApi("tenant", "csrf", () => reply({ flow: { ...stored, latest_revision: stored.revision, flow_definition: flowDefinition } }));
  const signal = new AbortController().signal;
  await expect(api.read("hello", signal)).rejects.toThrow(/schema version/i);
});

test("viewing a specific revision shows the standard saved revision notice", async () => {
  const flowDefinition = structuredClone(editorFixture.flowDefinition);
  const api = createEditorApi("tenant", "csrf", () => reply({ flow: { ...stored, flow_definition: flowDefinition } }));
  const snapshot = await api.read("hello", new AbortController().signal, stored.revision);
  expect(snapshot.document.notice).toBe("Viewing revision 2. This saved revision is read-only.");
});

test("save returns assigned question IDs from the exact written revision", async () => {
  const { setGuardrailQuestions } = await import("./guardrails");
  const q = { question: "In scope?", required_answer: "yes" as const };
  const draft = setGuardrailQuestions(editorFixture, "intake", "before_turn", [q]);
  const written = setGuardrailQuestions(draft, "intake", "before_turn", [{ ...q, id: "q_saved" }]);
  const api = createEditorApi("tenant", "csrf", () => reply({ flow: { ...stored, flow_definition: written.flowDefinition } }, 201));
  const result = await api.execute({ id: 1, action: "save", flowDefinition: draft.flowDefinition }, new AbortController().signal);
  expect(result.savedSource).toEqual(written.flowDefinition);
});

test("keeps the committed revision when its returned source lost an unassigned question", async () => {
  const { setGuardrailQuestions } = await import("./guardrails");
  const draft = setGuardrailQuestions(editorFixture, "intake", "before_turn", [{ question: "In scope?", required_answer: "yes" }]);
  const api = createEditorApi("tenant", "csrf", () => reply({ flow: stored }, 201));
  expect(await api.execute({ id: 1, action: "save", flowDefinition: draft.flowDefinition }, new AbortController().signal)).toMatchObject({ status: 201, flowId: "hello", revision: 2, questionIdsUnavailable: true });
});

test("a revision fetch decodes persisted draft issues on read", async () => {
  const first = { code: "missing_model_selection", path: ["defaults", "capabilities", "text_to_speech"], reason: "intake requires text_to_speech for agent replies." };
  const second = { code: "missing_model_selection", path: ["defaults", "capabilities", "decisions"], reason: "Choose a Decisions model for guardrails before publishing." };
  const api = createEditorApi("tenant", "csrf", () => reply({ flow: { ...stored, validation_errors: [first, second, { code: 1 }] } }));
  const snapshot = await api.read("hello", new AbortController().signal);
  expect(snapshot.validationErrors).toEqual([first, second]);
});

test("reads a literal __proto__ participant and its missing summary with exact integer source", async () => {
  const participant = { ...editorFixture.flowDefinition.participants.intake, exact_integer: "EXACT_INTEGER" };
  const flowDefinition = { ...editorFixture.flowDefinition, participants: { ["__proto__"]: participant } };
  const response = JSON.stringify({ flow: { ...stored, flow_definition: flowDefinition, voice_summaries: {
    defaults: {}, participants: { ["__proto__"]: { text_to_speech: null } },
  } } }).replaceAll('"__proto__"', '"__pr\\u006fto__"').replace('"EXACT_INTEGER"', "9007199254740993");

  const api = createEditorApi("tenant", "csrf", vi.fn(async () => new Response(response)));
  const snapshot = await api.read("hello", new AbortController().signal);
  expect(Object.hasOwn(snapshot.document.flowDefinition.participants, "__proto__")).toBe(true);
  expect(snapshot.document.flowDefinition.participants.__proto__).toMatchObject({ exact_integer: 9007199254740993n });
  expect(snapshot.voiceSummaries).toEqual({ '["__proto__","text_to_speech"]': null });
});
