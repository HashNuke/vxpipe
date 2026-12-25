import { useState } from "react";
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { DefaultsPanel } from "./defaults-panel";
import { editorFixture } from "./editorFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { SourceDocument } from "./types";
import { recommendedSelection } from "./seed";
import { createModelCatalogClient, type ModelCatalogClient } from "./model-catalog-client";
import { ModelCatalogClientContext } from "./model-catalog-context";

function Harness({ initial = editorFixture, catalog = modelCatalogFixture }: { initial?: SourceDocument; catalog?: typeof modelCatalogFixture }) {
  const [document, onChange] = useState(initial);
  return <><DefaultsPanel document={document} onChange={onChange} catalog={catalog} /><output data-testid="source">{JSON.stringify(document.flowDefinition)}</output></>;
}
const saved = () => JSON.parse(screen.getByTestId("source").textContent!);
async function chooseMode(name: string) {
  fireEvent.keyDown(screen.getByRole("combobox", { name: "AI agent type" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name }));
}

afterEach(cleanup);
test("choosing an unloaded model type fetches its recommended provider on demand", async () => {
  const requests: string[] = [];
  const client = createModelCatalogClient("tenant", async input => {
    const url = String(input);
    requests.push(url);
    return Response.json(url.includes("/models?") ? {models: modelCatalogFixture.speech_to_speech!.google} :
      {providers: [{id: "google", credential_available: true}]});
  });
  render(<ModelCatalogClientContext value={client}><Harness catalog={{}} /></ModelCatalogClientContext>);
  const modelPath = "/providers/google/models?capability=speech_to_speech";
  expect(requests.some(url => url.includes(modelPath))).toBe(false);
  await chooseMode("Speech-to-Speech");
  expect(await screen.findByRole("region", {name: "Speech-to-Speech (STS)"})).toBeVisible();
  expect(requests.filter(url => url.includes(modelPath))).toHaveLength(1);
});
test("default capability edits preserve participant overrides and untouched source", async () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.defaults = { capabilities: { speech_to_text: { provider: "deepgram", model: "flux-general-multi" } } };
  initial.flowDefinition.participants.intake!.capabilities = { text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "custom" } } };
  function Harness() {
    const [document, onChange] = useState(initial);
    return <><DefaultsPanel document={document} onChange={onChange} catalog={modelCatalogFixture} /><output data-testid="source">{JSON.stringify(document.flowDefinition)}</output></>;
  }
  render(<Harness />);
  const tts = within(screen.getByRole("region", { name: "Text-to-Speech (TTS)" }));
  fireEvent.keyDown(tts.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Deepgram" }));
  const saved = JSON.parse(screen.getByTestId("source").textContent!);
  expect(saved.defaults.capabilities.text_to_speech).toEqual({ provider: "deepgram", model: "flux" });
  expect(saved.defaults.capabilities.speech_to_text).toEqual(initial.flowDefinition.defaults.capabilities?.speech_to_text);
  expect(saved.participants).toEqual(initial.flowDefinition.participants);
  expect(saved.incoming_call).toEqual(initial.flowDefinition.incoming_call);
});


test("call model defaults show all six controls in order with an editable STT", () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.defaults = { model_type: "llm", capabilities: { speech_to_text: { provider: "deepgram", model: "flux-general-multi" } } };
  function Harness() {
    const [document, onChange] = useState(initial);
    return <><DefaultsPanel document={document} onChange={onChange} catalog={modelCatalogFixture} /><output data-testid="source">{JSON.stringify(document.flowDefinition)}</output></>;
  }
  render(<Harness />);
  const agentType = screen.getByRole("combobox", { name: "AI agent type" });
  expect(agentType).toHaveTextContent("LLM + Text-to-Speech");
  expect(agentType.parentElement?.closest(".border")).toBeNull();
  for (const region of screen.getAllByRole("region")) {
    expect(region).toHaveClass("border");
  }
  expect(screen.getAllByRole("region").map((region) => region.getAttribute("aria-label"))).toEqual([
    "Text-to-Speech (TTS)", "LLM", "Speech-to-Speech (STS)", "Speech-to-Text (STT)", "Decisions",
  ]);
  expect(screen.queryByText("Output speech to text")).not.toBeInTheDocument();
  expect(JSON.parse(screen.getByTestId("source").textContent!)).toEqual(initial.flowDefinition);
});

test("changing default AI type preserves every stored model and only fills the new path", async () => {
  const initial = structuredClone(editorFixture);
  const catalog = { ...modelCatalogFixture, speech_to_speech: { google: modelCatalogFixture.speech_to_speech!.google! } };
  const stt = { provider: "deepgram", model: "flux-general-en" };
  const sts = { provider: "google", model: "custom-sts", options: { voice: "custom" } };
  const llm = { provider: "google", model: "custom-llm" };
  const tts = { provider: "cartesia", model: "custom-tts" };
  initial.flowDefinition.defaults = { model_type: "llm", capabilities: {
    model_inference: llm,
    text_to_speech: tts, speech_to_text: stt,
  } };
  initial.flowDefinition.participants.intake!.capabilities = { model_inference: { provider: "google", model: "override" } };
  initial.flowDefinition.participants.reviewer = { type: "agent", prompt: "Review", capabilities: { speech_to_speech: sts } };
  render(<Harness initial={initial} catalog={catalog} />);
  await chooseMode("Speech-to-Speech");
  expect(screen.getByRole("region", { name: "Speech-to-Speech (STS)" })).toBeInTheDocument();
  expect(screen.getByRole("region", { name: "LLM" })).toBeInTheDocument();
  expect(screen.getByRole("region", { name: "Text-to-Speech (TTS)" })).toBeInTheDocument();
  expect(saved().defaults.model_type).toBe("speech_to_speech");
  expect(saved().defaults.capabilities.model_inference).toEqual(llm);
  expect(saved().defaults.capabilities.text_to_speech).toEqual(tts);
  expect(saved().defaults.capabilities.speech_to_text).toEqual(stt);
  expect(saved().defaults.capabilities.speech_to_speech).toEqual(recommendedSelection(catalog, "speech_to_speech", "google"));
  expect(saved().participants.intake).toEqual(initial.flowDefinition.participants.intake);
  expect(saved().participants.reviewer.capabilities).toEqual({ speech_to_speech: sts });
  expect(saved().participants.caller).toEqual(initial.flowDefinition.participants.caller);
  expect(saved().participants.specialist).toEqual(initial.flowDefinition.participants.specialist);
  expect(saved().incoming_call).toEqual(initial.flowDefinition.incoming_call);
  await chooseMode("LLM + Text-to-Speech");
  expect(saved().defaults.model_type).toBe("llm");
  expect(saved().defaults.capabilities.speech_to_speech).toEqual(recommendedSelection(catalog, "speech_to_speech", "google"));
  expect(saved().defaults.capabilities.model_inference).toEqual(llm);
  expect(saved().defaults.capabilities.text_to_speech).toEqual(tts);
  expect(saved().participants.reviewer.capabilities.speech_to_speech).toEqual(sts);
  expect(screen.getByRole("region", { name: "Speech-to-Speech (STS)" })).toBeInTheDocument();
});

test("saved STS defaults load without mutation and historical model controls stay disabled", () => {
  const initial = structuredClone(editorFixture);
  initial.readOnly = true;
  initial.flowDefinition.defaults = { model_type: "speech_to_speech", capabilities: { speech_to_speech: { provider: "google", model: "saved-sts" } } };
  render(<Harness initial={initial} />);
  expect(screen.getByRole("combobox", { name: "AI agent type" })).toHaveTextContent("Speech-to-Speech");
  expect(screen.getByRole("region", { name: "LLM" })).toBeInTheDocument();
  for (const control of screen.getAllByRole("combobox")) expect(control).toBeDisabled();
  expect(saved()).toEqual(initial.flowDefinition);
});

test("a default AI type without available recommended models stays selectable as an incomplete draft", async () => {
  render(<Harness catalog={{ ...modelCatalogFixture, speech_to_speech: {} }} />);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "AI agent type" }), { key: "ArrowDown" });
  expect(await screen.findByRole("option", { name: "Speech-to-Speech" })).not.toHaveAttribute("aria-disabled", "true");
  fireEvent.click(await screen.findByRole("option", { name: "Speech-to-Speech" }));
  expect(saved().defaults.model_type).toBe("speech_to_speech");
  expect(saved().defaults.capabilities.speech_to_speech).toBeUndefined();
  expect(screen.getByRole("region", { name: "Speech-to-Speech (STS)" })).toBeInTheDocument();
  expect(screen.queryByText(/loading models/i)).not.toBeInTheDocument();
});

test("a delayed stale fetch never overwrites a newer call type", async () => {
  let resolveSts!: (models: { id: string; name: string; default: boolean; voices: null }[]) => void;
  const stsGate = new Promise<{ id: string; name: string; default: boolean; voices: null }[]>((resolve) => { resolveSts = resolve; });
  const client = {
    providers: async () => [{ id: "google" }],
    models: async (_provider: string, kind: string) => (kind === "speech_to_speech" ? stsGate : []),
  } as unknown as ModelCatalogClient;
  render(<ModelCatalogClientContext value={client}><Harness catalog={{}} /></ModelCatalogClientContext>);
  await chooseMode("Speech-to-Speech");
  expect(saved().defaults.model_type).toBe("speech_to_speech");
  expect(await screen.findByText(/loading models/i)).toBeInTheDocument();
  await chooseMode("LLM + Text-to-Speech");
  expect(saved().defaults.model_type).toBe("llm");
  resolveSts(modelCatalogFixture.speech_to_speech!.google!.map((model) => ({ id: model.id, name: model.name, default: !!model.default, voices: null })));
  await new Promise((resolve) => setTimeout(resolve, 20));
  expect(saved().defaults.model_type).toBe("llm");
  expect(saved().defaults.capabilities.speech_to_speech).toBeUndefined();
});

test("a failed recommendation fetch keeps the selected type editable", async () => {
  const client = {
    providers: async () => [{ id: "google" }],
    models: async () => { throw new Error("down"); },
  } as unknown as ModelCatalogClient;
  render(<ModelCatalogClientContext value={client}><Harness catalog={{}} /></ModelCatalogClientContext>);
  await chooseMode("Speech-to-Speech");
  expect(saved().defaults.model_type).toBe("speech_to_speech");
  expect(saved().defaults.capabilities.speech_to_speech).toBeUndefined();
  expect(await screen.findByRole("alert")).toBeInTheDocument();
  expect(screen.getByRole("region", { name: "Speech-to-Speech (STS)" })).toBeInTheDocument();
  await chooseMode("LLM + Text-to-Speech");
  expect(saved().defaults.model_type).toBe("llm");
});
