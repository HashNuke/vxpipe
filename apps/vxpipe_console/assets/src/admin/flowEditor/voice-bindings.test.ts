import { expect, test } from "vitest";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { newFlow, recommendedSelection } from "./seed";
import { setDefaultAgentModelMode } from "./default-agent-models";
import { setAgentModelMode } from "./agent-models";
const names = Object.fromEntries(["google", "deepgram", "elevenlabs", "openai", "cartesia", "rime"].map(provider => [provider, [provider]]));
test("new selections from mode switches use configured credentials and preserve existing bindings", () => {
  const document = newFlow(modelCatalogFixture, { direction: "incoming" });
  const defaults = setDefaultAgentModelMode(document, "speech_to_speech", modelCatalogFixture, names);
  const speech = defaults.flowDefinition.defaults!.capabilities!.speech_to_speech!;
  expect(speech.credential_name).toBe(speech.provider);
  const participant = setAgentModelMode(document, "p2", "speech_to_speech");
  expect(participant.flowDefinition.participants.p2).toEqual({ ...document.flowDefinition.participants.p2, model_type: "speech_to_speech" });
  expect(participant.flowDefinition.participants.p2!.capabilities).toBeUndefined();
  expect(recommendedSelection(modelCatalogFixture, "text_to_speech", "elevenlabs", { elevenlabs: ["office"] }).credential_name).toBe("office");
  expect(recommendedSelection(modelCatalogFixture, "text_to_speech", "elevenlabs", { elevenlabs: ["default", "elevenlabs"] }).credential_name).toBe("elevenlabs");
});
