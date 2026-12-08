import { expect, test } from "vitest";
import { validateCredentialDraft } from "./validateCredentialDraft";

test("Morse connections persist a Base URL origin with no compatibility key", () => {
  for (const baseUrl of ["https://morsecode.vxpipe.com", "https://morsecode.vxpipe.com/"]) {
    expect(validateCredentialDraft({provider: "morse_code_api", values: {baseUrl}})).toBeNull();
  }
  for (const baseUrl of ["", "   ", "not-a-url", "https://morsecode.vxpipe.com/v1", "wss://morsecode.vxpipe.com"]) {
    expect(validateCredentialDraft({provider: "morse_code_api", values: {baseUrl}})).toMatch(/Base URL/);
  }
  expect(validateCredentialDraft({provider: "morse_code_api", values: {}})).toMatch(/Base URL/);
  expect(validateCredentialDraft({provider: "elevenlabs", values: {apiKey: "my compatibility key"}})).not.toBeNull();
});
