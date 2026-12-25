import { useState } from "react";
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { DefaultsPanel } from "./defaults-panel";
import { AgentModelsPanel } from "./agent-models-panel";
import { editorFixture } from "./editorFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { SourceDocument } from "./types";

afterEach(cleanup);

function DefaultsHarness({ initial = editorFixture }: { initial?: SourceDocument }) {
  const [document, onChange] = useState(initial);
  return <><DefaultsPanel document={document} onChange={onChange} catalog={modelCatalogFixture} /><output data-testid="source">{JSON.stringify(document.flowDefinition)}</output></>;
}

function AgentHarness({ initial = editorFixture, catalog = modelCatalogFixture }: { initial?: SourceDocument; catalog?: typeof modelCatalogFixture }) {
  const [document, onChange] = useState(initial);
  const props = { document, onChange, issues: [], catalog };
  return <><AgentModelsPanel {...props} participantKey="intake" /><output data-testid="source">{JSON.stringify(document.flowDefinition)}</output></>;
}

const saved = () => JSON.parse(screen.getByTestId("source").textContent!);

test("Call settings Models presents six controls in order", () => {
  render(<DefaultsHarness />);
  const regions = screen.getAllByRole("region").map((region) => region.getAttribute("aria-label"));
  const modelType = screen.getByRole("combobox", { name: "AI agent type" });
  // AI agent type first, then TTS, LLM, STS, STT, Decisions in one panel.
  expect(modelType).toBeInTheDocument();
  expect(regions).toEqual(["Text-to-Speech (TTS)", "LLM", "Speech-to-Speech (STS)", "Speech-to-Text (STT)", "Decisions"]);
  const firstRegion = document.querySelector('section[aria-label="Text-to-Speech (TTS)"]');
  expect((modelType.compareDocumentPosition(firstRegion!) & Node.DOCUMENT_POSITION_FOLLOWING) !== 0).toBe(true);
  expect(saved()).toEqual(editorFixture.flowDefinition);
});

test("Call settings type switch preserves every stored selection and fills only the new path", async () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.defaults = {
    model_type: "llm",
    capabilities: {
      model_inference: { provider: "google", model: "saved-llm" },
      text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "kept" }, credential_name: "office" },
      speech_to_text: { provider: "morse", model: "morse" },
    },
  };
  render(<DefaultsHarness initial={initial} />);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "AI agent type" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Speech-to-Speech" }));
  const next = saved();
  expect(next.defaults.model_type).toBe("speech_to_speech");
  expect(next.defaults.capabilities.model_inference).toEqual(initial.flowDefinition.defaults?.capabilities?.model_inference);
  expect(next.defaults.capabilities.text_to_speech).toEqual(initial.flowDefinition.defaults?.capabilities?.text_to_speech);
  expect(next.defaults.capabilities.speech_to_text).toEqual(initial.flowDefinition.defaults?.capabilities?.speech_to_text);
  expect(next.defaults.capabilities.speech_to_speech).toMatchObject({ provider: expect.any(String) });
  fireEvent.keyDown(screen.getByRole("combobox", { name: "AI agent type" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "LLM + Text-to-Speech" }));
  expect(saved().defaults.capabilities).toEqual(next.defaults.capabilities);
});

test("Agent Models shows inherited values editable and keeps an inactive override visible and marked", async () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.defaults = {
    model_type: "llm",
    capabilities: {
      model_inference: { provider: "google", model: "gemini-2.5-flash" },
      text_to_speech: { provider: "deepgram", model: "flux" },
      speech_to_text: { provider: "morse", model: "morse" },
    },
  };
  const intake = initial.flowDefinition.participants.intake;
  if (intake?.type !== "agent") throw new Error("expected agent");
  delete intake.model_type;
  intake.capabilities = { speech_to_speech: { provider: "google", model: "custom-sts", options: { voice: "distinct" }, credential_name: "distinct" } };
  render(<AgentHarness initial={initial} />);
  expect(screen.getByRole("combobox", { name: "Model type" })).toHaveTextContent("Inherit from call settings");
  // Effective LLM path shows inherited values and stays editable while inheriting.
  const llm = within(screen.getByRole("region", { name: "Language model" }));
  expect(llm.getByRole("combobox", { name: "Provider" })).toBeEnabled();
  // Inactive STS override remains visible, marked inactive, and editable.
  const sts = within(screen.getByRole("region", { name: "Speech to speech" }));
  expect(screen.getAllByText(/inactive/i).length).toBeGreaterThan(0);
  expect(screen.getAllByText(/inactive/i)[0]).toBeVisible();
  expect(sts.getByRole("combobox", { name: "Provider" })).toBeEnabled();
  expect(saved()).toEqual(initial.flowDefinition);
  // Editing the inactive override preserves the distinct credential and voice.
  fireEvent.keyDown(sts.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: /Google/ }));
  expect(saved().participants.intake.capabilities.speech_to_speech.provider).toBe("google");
});

test("Participant type switch writes only the type with incomplete defaults and no catalog fetch", async () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.defaults = {
    model_type: "llm",
    capabilities: { model_inference: { provider: "google", model: "gemini-2.5-flash" } },
  };
  const intake = initial.flowDefinition.participants.intake;
  if (intake?.type !== "agent") throw new Error("expected agent");
  delete intake.model_type;
  delete intake.capabilities;
  const snapshot = structuredClone(initial.flowDefinition);
  render(<AgentHarness initial={initial} catalog={{}} />);
  expect(screen.getByRole("combobox", { name: "Model type" })).toHaveTextContent("Inherit from call settings");
  // No mode is disabled and nothing loads: the switch needs no recommended model.
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Model type" }), { key: "ArrowDown" });
  expect(await screen.findByRole("option", { name: "Speech-to-Speech" })).not.toHaveAttribute("aria-disabled", "true");
  fireEvent.click(await screen.findByRole("option", { name: "Speech-to-Speech" }));
  const switched = saved();
  expect(switched.participants.intake.model_type).toBe("speech_to_speech");
  expect(switched.participants.intake).not.toHaveProperty("capabilities");
  expect(switched.defaults).toEqual(snapshot.defaults);
  expect(screen.queryByText(/loading models/i)).not.toBeInTheDocument();
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Model type" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Inherit from call settings" }));
  expect(saved()).toEqual(snapshot);
});
