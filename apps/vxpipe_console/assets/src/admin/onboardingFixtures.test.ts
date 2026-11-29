import { expect, test } from "vitest";
import { onboardingProvider } from "./onboardingFixtures";

test("the onboarding inventory presents working Rime speech", () => {
  expect(onboardingProvider("rime", "valid").services).toEqual(["Text to speech"]);
});

test("the onboarding inventory presents ElevenLabs transcription, synthesis and realtime speech", () => {
  expect(onboardingProvider("elevenlabs", "valid").services).toEqual(["Speech to text", "Text to speech", "Speech to speech"]);
});

test("Mistral lists all three independently selectable services", () => {
  expect(onboardingProvider("mistral", "valid").services).toEqual(["Speech to text", "Language model", "Text to speech"]);
});
