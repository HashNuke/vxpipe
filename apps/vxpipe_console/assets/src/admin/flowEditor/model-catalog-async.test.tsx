import { useState } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { CapabilityFields } from "./capability-fields";
import { ModelField } from "./model-field";
import { createModelCatalogClient } from "./model-catalog-client";
import { VoiceCatalogContext } from "../voiceCatalog";
import type { ModelCatalog } from "../modelCatalog";

afterEach(cleanup);

test("the pending Model control reserves its space with a visible skeleton", () => {
  render(<ModelField loading value="saved-model" path={["model"]} models={[]} onChange={vi.fn()} />);
  const control = screen.getByRole("combobox", {name: "Model"});
  expect(control).toBeDisabled();
  expect(control.querySelector('[data-slot="skeleton"]')).toBeVisible();
});

const reply = (value: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(value), { status }));

test("a saved speech selection reserves the voice control while its descriptor loads", () => {
  const client = createModelCatalogClient("tenant", () => new Promise<Response>(() => {}));
  render(<CapabilityFields kind="text_to_speech" path={["defaults", "capabilities", "text_to_speech"]}
    value={{provider: "rime", model: "mist", options: {speaker: "private-id"}}}
    catalog={{}} modelClient={client} onChange={vi.fn()} />);
  expect(screen.getByRole("status", {name: "Loading voice details"}).querySelector('[data-slot="skeleton"]')).toBeVisible();
  expect(screen.queryByText("private-id")).toBeNull();
});
const voiceClient = {
  describe: async () => ({ providerName: "Test", modelName: "Test model", search: true, filters: [] }),
  get: vi.fn(async (_scope: unknown, id: string) => ({ id, name: id, attributes: [] as const })),
  list: async () => ({ voices: [] as const, nextCursor: null as null }),
} as unknown as React.ComponentProps<typeof VoiceCatalogContext>["value"];

function transport() {
  return vi.fn((_input: RequestInfo | URL, _init?: RequestInit) => {
    const url = new URL(String(_input), "https://console.test");
    if (url.pathname.endsWith("/providers")) {
      return reply({ providers: [{ id: "deepgram", credential_available: true }, { id: "google", credential_available: true }] });
    }
    const provider = url.pathname.split("/").at(-2)!;
    const capability = url.searchParams.get("capability")!;
    const models = provider === "deepgram"
      ? [{ id: "flux", name: "Flux", default: true, voices: null }]
      : [{ id: "live", name: "Live", default: true, voices: null, languages: { multiple: false, default: "en", values: ["en"] } }];
    void capability;
    return reply({ models });
  });
}

test("model dropdown shows a skeleton until the selected provider list arrives", async () => {
  const fetch = transport();
  const client = createModelCatalogClient("tenant", fetch);
  let resolveProviders!: (value: Response) => void;
  const gated = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input).includes("/providers?")) return new Promise<Response>((resolve) => { resolveProviders = resolve; });
    return fetch(input, init);
  });
  const gatedClient = createModelCatalogClient("tenant", gated);
  void client;
  render(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="speech_to_text" path={["defaults", "capabilities", "speech_to_text"]}
      value={{ provider: "deepgram", model: "flux" }} catalog={{} as ModelCatalog}
      modelClient={gatedClient} onChange={vi.fn()} />
  </VoiceCatalogContext>);
  expect(screen.getByRole("status", { name: /loading models/i })).toBeInTheDocument();
  expect(screen.getByRole("combobox", { name: "Model" })).toBeDisabled();
  expect(gated.mock.calls.some(([url]) => String(url).includes("/models?"))).toBe(false);
  resolveProviders(await reply({ providers: [{ id: "deepgram", credential_available: true }] }));
  await waitFor(() => expect(gated).toHaveBeenCalledWith(expect.stringContaining("/providers/deepgram/models"), expect.anything()));
});

test("switching providers fetches that provider models lazily and memoizes the session", async () => {
  const fetch = transport();
  const client = createModelCatalogClient("tenant", fetch);
  const onChange = vi.fn();
  render(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="speech_to_text" path={["stt"]}
      value={{ provider: "deepgram", model: "flux" }}
      catalog={{ speech_to_text: { deepgram: [{ id: "flux", name: "Flux", default: true, voices: null }] } }}
      modelClient={client} onChange={onChange} />
  </VoiceCatalogContext>);
  await waitFor(() => expect(fetch.mock.calls.some(([url]) => String(url).includes("/providers?"))).toBe(true));
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Google AI Studio" }));
  expect(screen.getByRole("status", { name: /loading models/i })).toBeInTheDocument();
  await waitFor(() => expect(onChange).toHaveBeenCalledWith({ provider: "google", model: "live" }));
  const calls = fetch.mock.calls.filter(([url]) => String(url).includes("/models?"));
  expect(calls).toHaveLength(1);
  expect(String(calls[0]![0])).toContain("/providers/google/models");
});

test("speech and output speech share one provider request", async () => {
  const fetch = transport();
  const client = createModelCatalogClient("tenant", fetch);
  const onChange = vi.fn();
  render(<VoiceCatalogContext value={voiceClient}>
    <>
      <CapabilityFields kind="speech_to_text" path={["a"]} value={undefined} catalog={{}} modelClient={client} onChange={onChange} />
      <CapabilityFields kind="output_speech_to_text" path={["b"]} value={undefined} catalog={{}} modelClient={client} onChange={onChange} />
    </>
  </VoiceCatalogContext>);
  await waitFor(() => expect(fetch.mock.calls.filter(([url]) => String(url).includes("/providers?"))).toHaveLength(1));
});

test("descriptor consumers handle not-loaded without errors or layout jumps", async () => {
  const fetch = transport();
  const client = createModelCatalogClient("tenant", fetch);
  const { container } = render(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="speech_to_text" path={["stt"]}
      value={{ provider: "google", model: "live" }} catalog={{}} modelClient={client}
      conversationLanguages={["en"]} onChange={vi.fn()} />
  </VoiceCatalogContext>);
  const fieldset = container.querySelector("fieldset")!;
  const heightBefore = fieldset.getBoundingClientRect().height;
  expect(screen.getByRole("status", { name: /loading models/i })).toBeInTheDocument();
  await waitFor(() => expect(screen.queryByRole("status", { name: /loading models/i })).not.toBeInTheDocument());
  const heightAfter = fieldset.getBoundingClientRect().height;
  expect(Math.abs(heightAfter - heightBefore)).toBeLessThan(200);
  expect(await screen.findByRole("combobox", { name: "Model" })).toHaveTextContent("Live");
});

test("passive retry after a saved provider fetch fails keeps the saved model and voice without onChange", async () => {
  let modelCalls = 0;
  const fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/providers")) {
      return reply({ providers: [{ id: "rime", credential_available: true }] });
    }
    modelCalls += 1;
    if (modelCalls === 1) return reply({ error: "boom" }, 500);
    return reply({ models: [
      { id: "mist", name: "Mist", default: true, voices: { type: "free_text", parameter: "speaker", default: "default-voice" } },
      { id: "other", name: "Other", default: false, voices: null },
    ] });
  });
  const client = createModelCatalogClient("tenant", fetch);
  const onChange = vi.fn();
  const saved = { provider: "rime", model: "mist", options: { speaker: "private-id" } };
  render(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="text_to_speech" path={["tts"]}
      value={saved} catalog={{}} modelClient={client} onChange={onChange} />
  </VoiceCatalogContext>);
  await screen.findByRole("alert");
  expect(onChange).not.toHaveBeenCalled();
  expect(screen.getByRole("combobox", { name: "Model" })).toHaveTextContent("mist (saved)");
  fireEvent.click(screen.getByRole("button", { name: /retry loading models/i }));
  await waitFor(() => expect(fetch.mock.calls.filter(([url]) => String(url).includes("/models?"))).toHaveLength(2));
  await waitFor(() => expect(screen.queryByRole("alert")).not.toBeInTheDocument());
  expect(onChange).not.toHaveBeenCalled();
  expect(screen.getByRole("combobox", { name: "Model" })).toHaveTextContent("Mist");
});

test("switching from a pending provider to a cached provider drops the late response", async () => {
  let resolveDeepgram!: (value: Response) => void;
  let resolveOther!: (value: Response) => void;
  const base = transport();
  const fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input).includes("/providers/deepgram/models")) {
      return new Promise<Response>((resolve) => { resolveDeepgram = resolve; });
    }
    if (String(input).includes("/providers/other/models")) {
      return new Promise<Response>((resolve) => { resolveOther = resolve; });
    }
    return base(input, init);
  });
  const client = createModelCatalogClient("tenant", fetch);
  const googleModels = [{ id: "live", name: "Live", default: true, voices: null }];
  function Harness() {
    const [value, setValue] = useState({ provider: "google", model: "live" });
    return <VoiceCatalogContext value={voiceClient}>
      <CapabilityFields kind="speech_to_text" path={["stt"]} value={value}
        catalog={{ speech_to_text: { google: googleModels } }} modelClient={client} onChange={setValue as never} />
      <output data-testid="sel">{JSON.stringify(value)}</output>
    </VoiceCatalogContext>;
  }
  async function chooseProvider(name: string | RegExp) {
    fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
    fireEvent.click(await screen.findByRole("option", { name }));
  }
  render(<Harness />);
  await waitFor(() => expect(fetch.mock.calls.some(([url]) => String(url).includes("/providers?"))).toBe(true));
  await chooseProvider("Deepgram");
  expect(screen.getByRole("status", { name: /loading models/i })).toBeInTheDocument();
  await chooseProvider(/Google/);
  await waitFor(() => expect(screen.queryByRole("status", { name: /loading models/i })).not.toBeInTheDocument());
  expect(JSON.parse(screen.getByTestId("sel").textContent!)).toEqual({ provider: "google", model: "live" });
  resolveDeepgram(await reply({ models: [{ id: "flux", name: "Flux", default: true, voices: null }] }));
  await waitFor(() => expect(fetch.mock.calls.filter(([url]) => String(url).includes("deepgram/models"))).toHaveLength(1));
  await new Promise((resolve) => setTimeout(resolve, 50));
  expect(JSON.parse(screen.getByTestId("sel").textContent!)).toEqual({ provider: "google", model: "live" });
  expect(screen.queryByRole("status", { name: /loading models/i })).not.toBeInTheDocument();
  void resolveOther;
});

test("a late async completion calls the latest onChange without dropping concurrent edits", async () => {
  let resolveDeepgram!: (value: Response) => void;
  const base = transport();
  const fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input).includes("/providers/deepgram/models")) {
      return new Promise<Response>((resolve) => { resolveDeepgram = resolve; });
    }
    return base(input, init);
  });
  const client = createModelCatalogClient("tenant", fetch);
  const first = vi.fn();
  const latest = vi.fn();
  const googleModels = [{ id: "live", name: "Live", default: true, voices: null }];
  const view = render(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="speech_to_text" path={["stt"]}
      value={{ provider: "google", model: "live", vad: true }}
      catalog={{ speech_to_text: { google: googleModels } }} modelClient={client} onChange={first} />
  </VoiceCatalogContext>);
  await waitFor(() => expect(fetch.mock.calls.some(([url]) => String(url).includes("/providers?"))).toBe(true));
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Deepgram" }));
  expect(screen.getByRole("status", { name: /loading models/i })).toBeInTheDocument();
  view.rerender(<VoiceCatalogContext value={voiceClient}>
    <CapabilityFields kind="speech_to_text" path={["stt"]}
      value={{ provider: "google", model: "live", vad: false }}
      catalog={{ speech_to_text: { google: googleModels } }} modelClient={client} onChange={latest} />
  </VoiceCatalogContext>);
  resolveDeepgram(await reply({ models: [{ id: "flux", name: "Flux", default: true, voices: null }] }));
  await waitFor(() => expect(latest).toHaveBeenCalled());
  expect(first).not.toHaveBeenCalled();
  expect(latest).toHaveBeenCalledWith({ provider: "deepgram", model: "flux", vad: false });
});
