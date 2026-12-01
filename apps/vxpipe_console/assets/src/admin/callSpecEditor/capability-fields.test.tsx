import { useState } from "react";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import type { CatalogCapability, ModelCatalog } from "../modelCatalog";
import type { CapabilitySelection } from "./types";
import { CredentialNamesContext } from "./credential-names";
import { VoiceCatalogContext, type VoiceCatalogClient } from "../voiceCatalog";
import { CapabilityFields } from "./capability-fields";
import { modelCatalogFixture } from "../modelCatalogFixtures";

afterEach(cleanup);
const catalog: ModelCatalog = { text_to_speech: {
  deepgram: [{ id: "flux", name: "Flux", default: true, voices: { type: "free_text", parameter: "voice", default: "hannah" } }],
  other: [
    { id: "first", name: "First", default: false, voices: null },
    { id: "recommended", name: "Recommended model", default: true, options: { sample_rate: 24000 }, voices: { type: "list", parameter: "speaker", values: [
      { id: "a", name: "Alpha", default: false }, { id: "b", name: "Beta", default: true },
    ] } },
  ],
}, speech_to_text: {
  deepgram: [{ id: "flux-general-en", name: "Flux", default: true, voices: null }],
  google: [{ id: "live", name: "Live", default: true, voices: null }, { id: "next", name: "Next", default: false, voices: null }],
} };
const voiceClient: VoiceCatalogClient = {
  describe: async () => ({ providerName: "Test", modelName: "Test model", search: true, filters: [] }),
  get: vi.fn(async (_scope, id) => ({ id, name: id, attributes: [] })),
  list: async () => ({ voices: [{ id: "haley", name: "Haley", attributes: [] }, { id: "a", name: "Alpha", attributes: [] }], nextCursor: null }),
};
async function chooseVoice(name: string) {
  fireEvent.click(screen.getByRole("button", { name: /^Voice:/ }));
  fireEvent.click(await screen.findByRole("radio", { name: new RegExp(name) }));
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
}
function Harness({ initial, readOnly = false, kind = "text_to_speech" }: { initial?: CapabilitySelection; readOnly?: boolean; kind?: CatalogCapability }) {
  const [value, onChange] = useState(initial);
  return <VoiceCatalogContext value={voiceClient}><CapabilityFields kind={kind} path={["defaults", "capabilities", kind]} value={value} onChange={onChange} catalog={catalog} disabled={readOnly} />
    <output data-testid="selection">{JSON.stringify(value ?? null)}</output></VoiceCatalogContext>;
}
const saved = () => JSON.parse(screen.getByTestId("selection").textContent!);
async function choose(label: string, option: string) {
  fireEvent.keyDown(screen.getByRole("combobox", { name: label }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: option }));
}
test("choosing a provider selects its public recommended model and a separate voice picker", async () => {
  render(<Harness />);
  expect(saved()).toBeNull();
  await choose("Provider", "Deepgram");
  expect(saved()).toEqual({ provider: "deepgram", model: "flux" });
  expect(screen.getByRole("button", { name: "Voice: Choose a voice" })).toBeVisible();
  expect(screen.getByRole("combobox", { name: "Model" })).toHaveTextContent("Flux");
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Model" }), { key: "ArrowDown" });
  expect(await screen.findByRole("option", { name: "Flux (selected)" })).toHaveTextContent("Recommended");
  fireEvent.keyDown(screen.getByRole("listbox"), { key: "Escape" });
  expect(screen.queryByRole("combobox", { name: "Credential" })).not.toBeInTheDocument();
  await chooseVoice("Haley");
  expect(saved().model).toBe("flux");
  expect(saved().options.voice).toBe("haley");
});
test("switching providers resets model, voice and credentials using descriptor-owned options", async () => {
  render(<Harness initial={{ provider: "deepgram", model: "flux", credential_name: "production", options: { voice: "haley" }, provider_options: { old: true } }} />);
  await choose("Provider", "other");
  expect(saved()).toEqual({ provider: "other", model: "recommended", options: { sample_rate: 24000 } });
  await chooseVoice("Alpha");
  expect(saved()).toMatchObject({ options: { speaker: "a", sample_rate: 24000 } });
  await choose("Model", "First");
  expect(saved()).toEqual({ provider: "other", model: "first" });
  await choose("Model", "Recommended model");
  expect(screen.getByRole("button", { name: "Voice: Choose a voice" })).toBeVisible();
  expect(saved().options).toEqual({ sample_rate: 24000 });
});
test("existing credential bindings stay in source without a credential control", async () => {
  const initial = { provider: "deepgram", model: "flux", credential_name: "production", options: { voice: "custom", sample_rate: 48000 }, provider_options: { nested: { keep: [1, null] } } };
  render(<Harness initial={initial} />);
  expect(saved()).toEqual(initial);
  expect(screen.queryByRole("combobox", { name: "Credential" })).not.toBeInTheDocument();
  await chooseVoice("Haley");
  expect(saved()).toEqual({ ...initial, options: { ...initial.options, voice: "haley" } });
});
test("legacy combined model IDs stay visible without migration and can be explicitly replaced", async () => {
  const initial = { provider: "deepgram", model: "flux-haley-en", options: { encoding: "linear16" } };
  render(<Harness initial={initial} />);
  expect(saved()).toEqual(initial);
  expect(screen.getByRole("combobox", { name: "Model" })).toHaveTextContent("flux-haley-en (saved)");
  await choose("Model", "Flux");
  expect(saved()).toEqual({ provider: "deepgram", model: "flux" });
  await choose("Provider", "Not configured");
  expect(saved()).toBeNull();
});
test("historical selections disable every mutation control", () => {
  render(<Harness initial={{ provider: "deepgram", model: "flux", options: { voice: "saved" } }} readOnly />);
  for (const control of screen.getAllByRole("combobox")) expect(control).toBeDisabled();
  expect(screen.getByRole("button", { name: /^Voice:/ })).toBeDisabled();
});

test("advanced options are preserved without generic option controls", async () => {
  const initial = { provider: "deepgram", model: "flux", options: { voice: "custom", sample_rate: 24000 }, provider_options: { nested: { retries: 2 } } };
  render(<Harness initial={initial} />);
  expect(screen.queryByRole("region", { name: "Options" })).not.toBeInTheDocument();
  expect(screen.queryByRole("region", { name: "Provider options" })).not.toBeInTheDocument();
  await chooseVoice("Haley");
  expect(saved()).toEqual({ ...initial, options: { ...initial.options, voice: "haley" } });
});

test.each([true, false])("API-authored vad=%s survives provider and model changes without a control", async (vad) => {
  render(<Harness kind="speech_to_text" initial={{ provider: "deepgram", model: "flux-general-en", vad }} />);
  await choose("Provider", "Google AI Studio");
  expect(saved()).toEqual({ provider: "google", model: "live", vad });
  await choose("Model", "Next");
  expect(saved()).toEqual({ provider: "google", model: "next", vad });
  expect(screen.queryByRole("checkbox", { name: /vad/i })).not.toBeInTheDocument();
  expect(screen.queryByRole("switch", { name: /vad/i })).not.toBeInTheDocument();
});


test("voice requests use explicit and inherited connection names", async () => {
  const selection = { provider: "deepgram", model: "flux", credential_name: "office", options: { voice: "haley" } };
  const onChange = vi.fn();
  render(<VoiceCatalogContext value={voiceClient}><CapabilityFields kind="text_to_speech" path={["participant"]} value={selection} inherited={selection} catalog={catalog} onChange={onChange} /></VoiceCatalogContext>);
  await screen.findByRole("button", { name: "Voice: haley" });
  expect(voiceClient.get).toHaveBeenLastCalledWith(expect.objectContaining({ credential_name: "office" }), "haley", expect.any(AbortSignal));
  await chooseVoice("Alpha");
  expect(onChange).toHaveBeenCalledWith({ ...selection, options: { voice: "a" } });
});

test("without a catalog client the manual voice input is unavailable", () => {
  render(<CapabilityFields kind="text_to_speech" path={["voice"]} value={{ provider: "deepgram", model: "flux", options: { voice: "saved" } }} catalog={catalog} onChange={vi.fn()} />);
  expect(screen.queryByRole("textbox", { name: "Voice" })).not.toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Voice: Voice name unavailable" })).toBeDisabled();
  expect(screen.queryByText("saved")).toBeNull();
});


test("new provider selections bind to the configured connection while model changes keep it", async () => {
  render(<CredentialNamesContext value={{ deepgram: ["office"] }}><Harness /></CredentialNamesContext>);
  await choose("Provider", "Deepgram");
  expect(saved().credential_name).toBe("office");
  await chooseVoice("Haley");
  expect(saved()).toEqual({ provider: "deepgram", model: "flux", credential_name: "office", options: { voice: "haley" } });
});

test.each(["model_inference", "text_to_speech", "speech_to_text"] as const)("%s uses integration names and only the authorized catalog", async (kind) => {
  const models = [{ id: "test", name: "Test", default: true, voices: null }];
  render(<CapabilityFields kind={kind} path={[kind]} catalog={{ [kind]: { google: models, elevenlabs: models, morse: models } }} onChange={vi.fn()} />);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  expect((await screen.findAllByRole("option")).map(option => option.textContent)).toEqual(["Not configured", "ElevenLabs", "Google AI Studio", "MorseCode Local"]);
});

test("saved unavailable integrations retain their name and binding without appearing in new fields", async () => {
  const onChange = vi.fn();
  const value = { provider: "google", model: "saved-model", credential_name: "platform-google" };
  const props = { kind: "model_inference" as const, path: ["model"], catalog: {}, onChange };
  const view = render(<CapabilityFields {...props} value={value} />);
  expect(screen.getByRole("combobox", { name: "Provider" })).toHaveTextContent("Google AI Studio (saved)");
  expect(onChange).not.toHaveBeenCalled();
  view.rerender(<CapabilityFields {...props} />);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  expect((await screen.findAllByRole("option")).map(option => option.textContent)).toEqual(["Not configured"]);
});

test("replacing a speech model discards legacy hints scoped to its previous model", async () => {
  const initial = { provider: "other", model: "recommended", languages: ["en-GB"] };
  render(<Harness initial={initial} />);
  expect(saved()).toEqual(initial);
  await choose("Model", "First");
  expect(saved()).toEqual({ provider: "other", model: "first" });
});

test("TypeSafe selects the recommended Jev Decisions model with its configured credential", async () => {
  const onChange = vi.fn();
  render(<CredentialNamesContext value={{ jev: ["policy-team"] }}>
    <CapabilityFields kind="decisions" path={["defaults", "capabilities", "decisions"]} catalog={modelCatalogFixture} onChange={onChange} />
  </CredentialNamesContext>);
  await choose("Provider", "TypeSafe");
  expect(onChange).toHaveBeenCalledWith({ provider: "jev", model: "jev-1.14.0", credential_name: "policy-team" });
});

test("Cartesia recognition shows automatic detection or the six hints a call will send", async () => {
  const props = { kind: "speech_to_text" as const, path: ["stt"], catalog: modelCatalogFixture,
    conversationLanguages: ["nb-NO", "tl-PH", "tl", "yue-Hant-HK", "zh-CN", "en-GB", "es-MX", "pt-BR", "de-DE"], onChange: vi.fn() };
  const view = render(<CapabilityFields {...props} value={{ provider: "cartesia", model: "ink-2" }} />);
  expect(screen.getByText(/Auto-detects English, French, Hindi, Japanese and Spanish/)).toBeInTheDocument();
  view.rerender(<CapabilityFields {...props} value={{ provider: "cartesia", model: "ink-preview" }} />);
  expect(screen.getByText("Language hints: tl, yue, zh, en, es, pt")).toBeInTheDocument();
  view.rerender(<CapabilityFields {...props} conversationLanguages={[]} value={{ provider: "cartesia", model: "ink-preview" }} />);
  expect(screen.getByText(/Automatic language detection/)).toBeInTheDocument();
});

test("Sarvam shows the resolved locale for bare preferences and the English synthesis fallback", () => {
  const props = {kind: "text_to_speech" as const, path: ["voice"], value: {provider: "sarvam", model: "bulbul:v4-flash"},
    catalog: modelCatalogFixture, onChange: vi.fn()};
  const view = render(<CapabilityFields {...props} conversationLanguages={["en-US", "or"]} />);
  expect(screen.getByText(/or-IN/)).toBeVisible();
  view.rerender(<CapabilityFields {...props} conversationLanguages={["ur-PK"]} />);
  expect(screen.getByText(/English \(India\).*en-IN/)).toBeVisible();
});

test.each([{preferences: []}, {preferences: ["es-MX", "en-US"]}, {preferences: ["zu-ZA"]}])("ZenMux explains text-driven synthesis for $preferences", async ({preferences}) => {
  render(<VoiceCatalogContext value={voiceClient}><CapabilityFields kind="text_to_speech" path={["tts"]} catalog={modelCatalogFixture}
    value={{ provider: "zenmux", model: "google/gemini-3.1-flash-tts-preview", options: { voice: "Puck" } }}
    onChange={vi.fn()} conversationLanguages={preferences} /></VoiceCatalogContext>);
  expect(screen.getByText("ZenMux uses the language of the input text.")).toBeVisible();
  expect(await screen.findByRole("button", {name: "Voice: Puck"})).toBeVisible();
});

test("opening an existing ZenMux selection without a voice prompts for a choice", async () => {
  const onChange = vi.fn();
  render(<VoiceCatalogContext value={voiceClient}><CapabilityFields kind="text_to_speech" path={["tts"]} catalog={modelCatalogFixture}
    value={{provider: "zenmux", model: "google/gemini-3.1-flash-tts-preview"}} onChange={onChange} /></VoiceCatalogContext>);
  expect(await screen.findByRole("button", {name: "Voice: Choose a voice"})).toBeVisible();
  expect(onChange).not.toHaveBeenCalled();
});

test("a model using speaker leaves the voice unselected when the selection omits the option", async () => {
  const get = vi.fn(async () => ({id: "b", name: "Beta", attributes: []}));
  render(<VoiceCatalogContext value={{...voiceClient, get}}><CapabilityFields kind="text_to_speech"
    path={["defaults", "capabilities", "text_to_speech"]} catalog={catalog}
    value={{provider:"other",model:"recommended"}} onChange={vi.fn()} /></VoiceCatalogContext>);
  expect(await screen.findByRole("button", {name: "Voice: Choose a voice"})).toBeVisible();
  expect(get).not.toHaveBeenCalled();
});

test("searching models by id supports keyboard selection", async () => {
  render(<Harness kind="speech_to_text" initial={{ provider: "deepgram", model: "retired" }} />);
  fireEvent.click(screen.getByRole("combobox", { name: "Model" }));
  const search = await screen.findByPlaceholderText("Search models…");
  fireEvent.change(search, { target: { value: "general-en" } });
  expect(screen.getAllByRole("option")).toHaveLength(1);
  fireEvent.keyDown(search, { key: "Enter" });
  expect(saved().model).toBe("flux-general-en");
});

test("Mistral opens without an unavailable conversation-language filter", async () => {
  const list = vi.fn(voiceClient.list);
  render(<VoiceCatalogContext value={{...voiceClient, list}}>
    <CapabilityFields kind="text_to_speech" path={["tts"]} catalog={{text_to_speech: {mistral: [{
      id: "voxtral", name: "Voxtral", default: true, voices: {type: "free_text", parameter: "voice", default: "voice_447"},
      languages: {default: "input_text", multiple: false, values: ["en", "fr"]},
    }]}}} value={{provider: "mistral", model: "voxtral", options: {voice: "voice_447"}}} conversationLanguages={["zu-ZA"]} onChange={vi.fn()} />
  </VoiceCatalogContext>);
  fireEvent.click(await screen.findByRole("button", {name: "Voice: voice_447"}));
  await screen.findByRole("radio", {name: /Haley/});
  expect(list).toHaveBeenCalledWith(expect.anything(), expect.objectContaining({filters: {}}), expect.anything());
});

test("reopening the model picker marks and highlights the current model", async () => {
  render(<Harness kind="speech_to_text" initial={{ provider: "google", model: "live" }} />);
  await choose("Model", "Next");
  fireEvent.click(screen.getByRole("combobox", { name: "Model" }));
  const current = await screen.findByRole("option", { name: /Next/ });
  const other = screen.getByRole("option", { name: "Live" });
  expect(current).toHaveAttribute("aria-selected", "true");
  expect(other).toHaveAttribute("aria-selected", "false");
  expect(current).toHaveAccessibleName("Next (selected)");
  expect(current.querySelector(".sr-only")).toHaveTextContent("(selected)");
  expect(current.querySelector("svg")).toBeVisible();
  expect(current.querySelector("svg")).not.toHaveClass("invisible");
  expect(other.querySelector("svg")).toHaveClass("invisible");
  fireEvent.keyDown(screen.getByPlaceholderText("Search models…"), { key: "Enter" });
  expect(saved().model).toBe("next");
});
