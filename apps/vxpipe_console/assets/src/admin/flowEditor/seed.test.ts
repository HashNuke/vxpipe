import { expect, test } from "vitest";
import { newFlow, recommendedSelection } from "./seed";
import { validateSource } from "./validation";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { ModelCatalog } from "../modelCatalog";

test("outgoing seeds dial the selected service and use the outgoing first-message default", () => {
  const document = newFlow(modelCatalogFixture, { direction: "outgoing", service: "office" });
  expect(document.flowDefinition.defaults).toMatchObject({
    model_type: "llm",
    capabilities: {
      model_inference: { model: expect.any(String) },
      text_to_speech: { model: expect.any(String) },
      speech_to_text: { model: expect.any(String) },
    },
  });
  expect(document.flowDefinition.incoming_call).toBeUndefined();
  expect(document.flowDefinition.outgoing_call).toEqual({ callee: "p1", handled_by: "p2" });
  expect(document.flowDefinition.participant_key_sequence).toBe(2);
  expect(document.flowDefinition.participants.p1).toMatchObject({ type: "human", name: "Callee", connection: { service: "office", mode: "dial", admission: "start_call" } });
  expect(document.flowDefinition.participants.p2).not.toHaveProperty("first_message");
  expect(document.flowDefinition.participants.p2).toHaveProperty("prompt", "");
  expect(validateSource(document.flowDefinition).map((issue) => issue.path)).toEqual([["participants", "p2", "prompt"]]);
  expect(() => newFlow(modelCatalogFixture, { direction: "outgoing", service: "web" })).toThrow("phone service");
});

test("a new flow starts with an incoming web caller and agent using the catalog recommendation", () => {
  const catalog: ModelCatalog = { model_inference: { custom: [
    { id: "old-model", name: "Old", default: false, voices: null },
    { id: "new-model", name: "New", default: true, voices: null },
  ] } };
  const doc = newFlow(catalog, { direction: "incoming" });
  expect(doc.readOnly).toBe(false);
  expect(doc.flowDefinition.incoming_call).toEqual({ caller: "p1", handled_by: "p2" });
  expect(doc.flowDefinition.participant_key_sequence).toBe(2);
  expect(doc.flowDefinition.participants.p1).toMatchObject({ type: "human", name: "Caller", connection: { service: "web", mode: "receive", admission: "start_call" } });
  expect(doc.flowDefinition.participants.p2).toMatchObject({ type: "agent", name: "Agent", first_message: { mode: "wait_for_input" }, transfers: [], tools: {} });
  expect(doc.flowDefinition.defaults?.capabilities).toEqual({ model_inference: { provider: "custom", model: "new-model" } });
  expect(doc.flowDefinition.participants.p2).toHaveProperty("prompt", "");
  expect(validateSource(doc.flowDefinition).map((issue) => issue.path)).toEqual(expect.arrayContaining([
    ["participants", "p2", "prompt"],
    ["defaults", "capabilities", "text_to_speech"],
  ]));
  expect(validateSource(doc.flowDefinition).some((issue) => issue.code === "missing_model_selection")).toBe(true);
  doc.flowDefinition.participants.p2!.description = "Changed";
  expect(newFlow(catalog, { direction: "incoming" }).flowDefinition.participants.p2?.description).toBeUndefined();
});

test("TTS recommendations keep the public model ID and leave the voice unselected", () => {
  expect(recommendedSelection(modelCatalogFixture, "text_to_speech", "deepgram")).toEqual({ provider: "deepgram", model: "flux" });
  const rime = recommendedSelection(modelCatalogFixture, "text_to_speech", "rime");
  expect(rime).toEqual({ provider: "rime", model: "coda" });
  expect(recommendedSelection(modelCatalogFixture, "speech_to_speech", "openai").options).toHaveProperty("voice");
});

test("new source prefers the existing Google default and fails clearly without a runnable model catalog", () => {
  expect(newFlow(modelCatalogFixture, { direction: "incoming" }).flowDefinition.defaults?.capabilities?.model_inference?.provider).toBe("google");
  expect(() => newFlow({}, { direction: "incoming" })).toThrow("model");
  expect(() => recommendedSelection(modelCatalogFixture, "text_to_speech", "missing")).toThrow("model");
});

test("adapter-owned public options accompany a recommended model", () => {
  const catalog: ModelCatalog = { speech_to_text: { deepgram: [{ id: "flux-general-multi", name: "Flux", default: true, voices: null, options: { encoding: "linear16", sample_rate: 48000 } }] } };
  expect(recommendedSelection(catalog, "speech_to_text", "deepgram")).toEqual({ provider: "deepgram", model: "flux-general-multi", options: { encoding: "linear16", sample_rate: 48000 } });
});

test("incoming and outgoing starter agents include Hangup", () => {
  for (const choice of [{ direction: "incoming" }, { direction: "outgoing", service: "office" }] as const) {
    const doc = newFlow(modelCatalogFixture, choice);
    expect(doc.flowDefinition.participants.p2).toHaveProperty("tools.hangup", { type: "platform", tool: "hangup" });
  }
});
