import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { CapabilityFields } from "./capability-fields";
import { NewCallSpec } from "./new-call-spec";
import { setAgentModelMode } from "./agent-models";
import { setDefaultAgentModelMode } from "./default-agent-models";
import { newCallSpec } from "./seed";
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
  const onCreate = vi.fn();
  render(<NewCallSpec catalog={{}} modelClient={client} services={[]} servicesHref="#services" onCreate={onCreate} onCancel={vi.fn()} />);
  fireEvent.click(screen.getByRole("radio", { name: /incoming call/i }));
  await waitFor(() => expect(screen.getByRole("button", { name: "Create call spec" })).not.toBeDisabled());
  expect(models).toHaveBeenCalledTimes(1);
  expect(String(models.mock.calls[0]?.[0])).toBe("google");
  fireEvent.click(screen.getByRole("button", { name: "Create call spec" }));
  expect(onCreate).toHaveBeenCalledTimes(1);
  expect(models.mock.calls.every(([provider]) => provider === "google")).toBe(true);
});

test("a new draft uses the next runnable provider when Google's model list is empty", async () => {
  const client = testClient(["google", "openai", "zenmux"], async provider =>
    provider === "google" ? [] : [{id: "usable", name: "Usable", default: false, voices: null}]);
  const onCreate = vi.fn();
  render(<NewCallSpec catalog={{}} modelClient={client} services={[]} servicesHref="#" onCreate={onCreate} onCancel={vi.fn()} />);
  fireEvent.click(screen.getByRole("radio", {name: /incoming call/i}));
  const create = screen.getByRole("button", {name: "Create call spec"});
  await waitFor(() => expect(create).toBeEnabled());
  fireEvent.click(create);
  expect(onCreate.mock.calls[0]?.[0].source.defaults.capabilities.model_inference).toEqual({provider: "openai", model: "usable"});
  expect(client.models).toHaveBeenCalledTimes(2);
});

test("mode toggles select a recommended model without extra provider fetches", () => {
  const document = newCallSpec(modelCatalogFixture, { direction: "incoming" });
  const kinds = modelCatalogFixture.speech_to_speech ?? {};
  const firstProvider = Object.keys(kinds).sort()[0]!;
  const speech = setAgentModelMode(document, "assistant", "speech_to_speech", modelCatalogFixture);
  expect(speech.source.participants.assistant.capabilities?.speech_to_speech?.model).toBe(
    kinds[firstProvider]!.find((model) => model.default)!.id);
  const defaults = setDefaultAgentModelMode(document, "speech_to_speech", modelCatalogFixture);
  expect(defaults.source.defaults?.capabilities?.speech_to_speech?.provider).toBeTruthy();
});
