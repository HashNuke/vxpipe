import { validateSource } from "./validation";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { CapabilityFields } from "./capability-fields";
import { loadIncomingDraft } from "./new-flow";
import { setAgentModelMode } from "./agent-models";
import { setDefaultAgentModelMode } from "./default-agent-models";
import { newFlow } from "./seed";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { VoiceCatalogContext } from "../voiceCatalog";
import type { ModelCatalog, ModelDescriptor } from "../modelCatalog";
import type { ModelCatalogClient } from "./model-catalog-client";
import type { CapabilitySelection } from "./types";

afterEach(cleanup);

const voiceClient = {
  describe: async () => ({ providerName: "Test", modelName: "Test model", search: true, filters: [] }),
  get: vi.fn(async (_scope: unknown, id: string) => ({ id, name: id, attributes: [] as const })),
  list: async () => ({ voices: [] as const, nextCursor: null as null }),
} as unknown as React.ComponentProps<typeof VoiceCatalogContext>["value"];

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => { resolve = res; reject = rej; });
  return { promise, resolve, reject };
}

function testClient(providers: string[], modelsImpl: (provider: string) => Promise<ModelDescriptor[]>) {
  return {
    providers: async () => providers.map((id) => ({ id })),
    models: vi.fn(modelsImpl),
  } as unknown as ModelCatalogClient;
}

async function choose(label: string, option: string) {
  fireEvent.keyDown(screen.getByRole("combobox", { name: label }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: option }));
}

test("slow first response never replaces later provider selection", async () => {
  const gateA = deferred<ModelDescriptor[]>();
  const gateB = deferred<ModelDescriptor[]>();
  const modelsA: ModelDescriptor[] = [{ id: "a-model", name: "A", default: true, voices: null }];
  const modelsB: ModelDescriptor[] = [{ id: "b-model", name: "B", default: true, voices: null }];
  const client = testClient(["a", "b"], (provider) => (provider === "a" ? gateA.promise : gateB.promise));
  const onChange = vi.fn();
  render(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="speech_to_text" path={["stt"]} value={undefined}
      catalog={{} as ModelCatalog} modelClient={client} onChange={onChange} />
  </VoiceCatalogContext>);
  await waitFor(() => expect(screen.getByRole("combobox", { name: "Provider" })).toBeInTheDocument());
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "a" }));
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "b" }));
  gateB.resolve(modelsB);
  await waitFor(() => expect(onChange).toHaveBeenCalledWith({ provider: "b", model: "b-model" }));
  gateA.resolve(modelsA);
  await new Promise((r) => setTimeout(r, 20));
  expect(onChange).toHaveBeenCalledTimes(1);
  expect(onChange).not.toHaveBeenCalledWith(expect.objectContaining({ provider: "a" }));
});

test("slow response never replaces later clearing to none", async () => {
  const gate = deferred<ModelDescriptor[]>();
  const client = testClient(["a"], () => gate.promise);
  const onChange = vi.fn();
  render(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="speech_to_text" path={["stt"]} value={undefined}
      catalog={{} as ModelCatalog} modelClient={client} onChange={onChange} />
  </VoiceCatalogContext>);
  await waitFor(() => expect(screen.getByRole("combobox", { name: "Provider" })).toBeInTheDocument());
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "a" }));
  await choose("Provider", "Not configured");
  expect(onChange).toHaveBeenCalledWith(undefined);
  gate.resolve([{ id: "a-model", name: "A", default: true, voices: null }]);
  await new Promise((r) => setTimeout(r, 20));
  expect(onChange).toHaveBeenCalledTimes(1);
});

test("newer document edits survive a still-current slow load", async () => {
  const gate = deferred<ModelDescriptor[]>();
  const client = testClient(["google"], () => gate.promise);
  const onChange = vi.fn();
  const initial = { provider: "deepgram", model: "flux-general-en", vad: true } as CapabilitySelection;
  const view = render(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="speech_to_text" path={["stt"]} value={initial}
      catalog={{ speech_to_text: { deepgram: [{ id: "flux-general-en", name: "Flux", default: true, voices: null }] } }}
      modelClient={client} onChange={onChange} />
  </VoiceCatalogContext>);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Google AI Studio" }));
  view.rerender(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="speech_to_text" path={["stt"]} value={{ provider: "deepgram", model: "flux-general-en", vad: false } as CapabilitySelection}
      catalog={{ speech_to_text: { deepgram: [{ id: "flux-general-en", name: "Flux", default: true, voices: null }] } }}
      modelClient={client} onChange={onChange} />
  </VoiceCatalogContext>);
  gate.resolve([{ id: "live", name: "Live", default: true, voices: null }]);
  await waitFor(() => expect(onChange).toHaveBeenCalled());
  expect(onChange).toHaveBeenCalledWith({ provider: "google", model: "live", vad: false });
});

test("empty models recover with retry and keep provider selectable", async () => {
  const live: ModelDescriptor[] = [{ id: "live", name: "Live", default: true, voices: null }];
  let calls = 0;
  const client = testClient(["google"], async () => (++calls === 1 ? [] : live));
  const onChange = vi.fn();
  render(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="speech_to_text" path={["stt"]} value={undefined}
      catalog={{} as ModelCatalog} modelClient={client} onChange={onChange} />
  </VoiceCatalogContext>);
  await waitFor(() => expect(screen.getByRole("combobox", { name: "Provider" })).toBeInTheDocument());
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Google AI Studio" }));
  await waitFor(() => expect(screen.getByRole("alert")).toBeInTheDocument());
  expect(onChange).not.toHaveBeenCalled();
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  expect(await screen.findByRole("option", { name: "Google AI Studio" })).toBeInTheDocument();
  fireEvent.keyDown(screen.getByRole("listbox"), { key: "Escape" });
  fireEvent.click(screen.getByRole("button", { name: /retry/i }));
  await waitFor(() => expect(onChange).toHaveBeenCalledWith({ provider: "google", model: "live" }));
});

test("fetch rejection recovers with retry without unhandled rejection", async () => {
  const live: ModelDescriptor[] = [{ id: "live", name: "Live", default: true, voices: null }];
  const errors: unknown[] = [];
  const onUnhandled = (event: PromiseRejectionEvent) => { errors.push(event.reason); event.preventDefault(); };
  window.addEventListener("unhandledrejection", onUnhandled);
  try {
    let calls = 0;
    const client = testClient(["google"], async () => (++calls === 1 ? Promise.reject(new Error("down")) : live));
    const onChange = vi.fn();
    render(<VoiceCatalogContext value={voiceClient}>
      <CapabilityFields kind="speech_to_text" path={["stt"]} value={undefined}
        catalog={{} as ModelCatalog} modelClient={client} onChange={onChange} />
    </VoiceCatalogContext>);
    fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
    fireEvent.click(await screen.findByRole("option", { name: "Google AI Studio" }));
    await waitFor(() => expect(screen.getByRole("alert")).toBeInTheDocument());
    expect(onChange).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: /retry/i }));
    await waitFor(() => expect(onChange).toHaveBeenCalledWith({ provider: "google", model: "live" }));
    await new Promise((r) => setTimeout(r, 20));
    expect(errors).toEqual([]);
  } finally {
    window.removeEventListener("unhandledrejection", onUnhandled);
  }
});

test("leaving the field discards an unfinished selection", async () => {
  const gate = deferred<ModelDescriptor[]>();
  const client = testClient(["a"], () => gate.promise);
  const onChange = vi.fn();
  const view = render(<CapabilityFields kind="speech_to_text" path={["participants","caller","stt"]}
    catalog={{}} modelClient={client} onChange={onChange} />);
  await choose("Provider", "a");
  view.unmount();
  gate.resolve([{id: "a-model", name: "A", default: true, voices: null}]);
  await gate.promise;
  expect(onChange).not.toHaveBeenCalled();
});

test("new drafts fetch only the seeded provider models", async () => {
  const models = vi.fn(async (provider: string): Promise<ModelDescriptor[]> => [{ id: `${provider}-model`, name: provider, default: true, voices: null }]);
  const client = { providers: async () => [{ id: "openai" }, { id: "google" }], models } as unknown as ModelCatalogClient;
  const draft = await loadIncomingDraft(client, new AbortController().signal);
  expect(models).toHaveBeenCalledTimes(3);
  expect(Object.keys(draft.flowDefinition.defaults!.capabilities!).sort()).toEqual(["model_inference", "speech_to_text", "text_to_speech"]);
});

test("a new draft uses the next runnable provider when Google's model list is empty", async () => {
  const client = testClient(["google", "openai", "zenmux"], async provider =>
    provider === "google" ? [] : [{id: "usable", name: "Usable", default: false, voices: null}]);
  const draft = await loadIncomingDraft(client, new AbortController().signal);
  expect(draft.flowDefinition.defaults?.capabilities?.model_inference).toEqual({provider: "openai", model: "usable"});
  expect(draft.flowDefinition.defaults?.capabilities?.text_to_speech).toBeUndefined();
});

test("only the call type switch fills an available recommendation", () => {
  const document = newFlow(modelCatalogFixture, { direction: "incoming" });
  const speech = setAgentModelMode(document, "p2", "speech_to_speech");
  expect(speech.flowDefinition.participants.p2).toEqual({ ...document.flowDefinition.participants.p2, model_type: "speech_to_speech" });
  const defaults = setDefaultAgentModelMode(speech, "speech_to_speech", modelCatalogFixture);
  expect(defaults.flowDefinition.defaults?.capabilities?.speech_to_speech?.provider).toBeTruthy();
  expect(defaults.flowDefinition.participants.p2).toEqual(speech.flowDefinition.participants.p2);
});

test("the phone draft requires a destination and no model or speech service", async () => {
  const id = "e9cbb112-6351-4212-987a-9710d872a801";
  const service = "asterisk_" + id;
  const providers = vi.fn(async () => []);
  const client = { providers } as unknown as ModelCatalogClient;
  const { flowDefinition } = await loadIncomingDraft(client, new AbortController().signal, {
    asteriskAccounts: [{ id, service, extension: "2125", name: "Library" }], telephonyServices: [],
  });
  expect(providers).toHaveBeenCalledTimes(1);
  expect(flowDefinition.incoming_call).toEqual({ caller: "p1", handled_by: "p2", phone_handler: {} });
  expect(flowDefinition.participants.p1).toMatchObject({ connection: { service: "web" } });
  const staff = flowDefinition.participants.p2;
  if (staff?.type !== "human") throw new Error("Missing staff phone");
  expect(staff.connection).toMatchObject({ mode: "dial", service, sip_credential_id: id, number: "" });
  expect(validateSource(flowDefinition).map(issue => issue.path)).toContainEqual(["participants", "p2", "connection", "number"]);
  staff.connection.number = "1002";
  expect(validateSource(flowDefinition)).toEqual([]);
});

test("a carrier-only draft never invents a destination or caller ID", async () => {
  const client = testClient([], async () => []);
  const { flowDefinition } = await loadIncomingDraft(client, new AbortController().signal, {
    telephonyServices: [{ key: "office", name: "Office", provider: "twilio" }],
  });
  expect(flowDefinition.participants.p2).toMatchObject({ type: "human", connection: { mode: "dial", service: "office", number: "" } });
  expect(flowDefinition.participants.p2).not.toHaveProperty("connection.caller_id");
  expect(flowDefinition.defaults?.capabilities).toEqual({});
});

test("phones do not replace an available language model or mask a catalog failure", async () => {
  const phones = { telephonyServices: [{ key: "office", name: "Office", provider: "twilio" as const }] };
  const signal = new AbortController().signal;
  const available = testClient(["google"], async () => [{ id: "usable", name: "Usable", default: false, voices: null }]);
  expect((await loadIncomingDraft(available, signal, phones)).flowDefinition.participants.p2?.type).toBe("agent");
  const empty = testClient(["google"], async () => []);
  expect((await loadIncomingDraft(empty, signal, phones)).flowDefinition.incoming_call?.phone_handler).toEqual({});
  const failed = testClient(["google"], async () => { throw new Error("offline"); });
  await expect(loadIncomingDraft(failed, signal, phones)).rejects.toThrow("offline");
});
