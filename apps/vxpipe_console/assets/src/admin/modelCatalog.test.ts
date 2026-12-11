import { expect, test } from "vitest";
import { parseModelCatalog } from "./modelCatalog";
import { modelCatalogFixture } from "./modelCatalogFixtures";

const model = { id: "flux", name: "Flux", default: true, voices: { type: "free_text", default: "hannah", parameter: "voice" } };

test("parses the backend model and separate voice contract", () => {
  const catalog = { text_to_speech: { deepgram: [model] } };
  expect(parseModelCatalog(catalog)).toEqual(catalog);
});

test("a malformed catalog cannot silently replace provider recommendations", () => {
  for (const value of [{ speech_to_text: { deepgram: [{ ...model, options: "invalid" }] } }, null, [], { unknown: {} }, { text_to_speech: { deepgram: [] } },
    { text_to_speech: { deepgram: [model, { ...model, id: "duplicate-default" }] } },
    { text_to_speech: { deepgram: [{ ...model, voices: { type: "free_text", default: "hannah" } }] } },
  ]) expect(() => parseModelCatalog(value)).toThrow("Model catalog could not be loaded");
});

test.each(["speech_to_text", "text_to_speech"] as const)(
  "the Console fixture offers a default model for every enabled speech provider in %s",
  (capability) => {
    for (const provider of ["cartesia", "soniox", "inworld", "sarvam", "assemblyai", "mistral", "fish_audio"]) {
      expect(modelCatalogFixture[capability]?.[provider]?.filter(model => model.default), provider).toHaveLength(1);
    }
  },
);

test("MiniMax offers one recommended synthesis model and no transcription models", () => {
  expect(modelCatalogFixture.text_to_speech?.minimax?.filter(model => model.default).map(model => model.id)).toEqual(["speech-2.8-turbo"]);
  expect(modelCatalogFixture.speech_to_text?.minimax).toBeUndefined();
});

test("the native speech catalog omits Deepgram and Rime", () => {
  expect(modelCatalogFixture.speech_to_speech).not.toHaveProperty("deepgram");
  expect(modelCatalogFixture.speech_to_speech).not.toHaveProperty("rime");
});

test("speech-only providers stay out of model inference", () => {
  expect(modelCatalogFixture.model_inference).not.toHaveProperty("sarvam");
  expect(modelCatalogFixture.model_inference).not.toHaveProperty("inworld");
});

test("retiring an LLM recommendation keeps the remaining catalog readable", () => {
  for (const models of [[], [{id: "new", name: "New", default: false, voices: null}]]) {
    const catalog = {model_inference: {google: models}};
    expect(parseModelCatalog(catalog)).toEqual(catalog);
  }
});
