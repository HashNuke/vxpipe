import type { CredentialDraft, ServiceProvider } from "./serviceTypes";
import { credentialRegions } from "./credentials/credentialRegions";

const apiKeyPattern = /^[\x21-\x7E]+$/;
const twilioAccountSidPattern = /^AC[0-9a-fA-F]{32}$/;

function byteLength(value: string) {
  return new TextEncoder().encode(value).length;
}

function maximumApiKeyBytes(provider: ServiceProvider) {
  return provider === "telnyx" ? 4_096 : 8_192;
}

export function validateCredentialDraft(draft: CredentialDraft, keepRegion = false): string | null {
  if (draft.name !== undefined && !/^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/.test(draft.name))
    return "Start the service name with a letter or number. Use up to 128 letters, numbers, underscores, or hyphens.";
  if (draft.provider !== "twilio") {
    const { region, apiKey = "", publicKey } = draft.values;
    const choices = credentialRegions[draft.provider];
    if (choices && !(keepRegion && !region) && !choices.some(({ value }) => value === region)) {
      return draft.provider === "soniox" ? "Select the project region." : "Select a region.";
    }
    if (draft.provider === "morse_code_api") {
      const origin = draft.values.baseUrl ?? "";
      try {
        const url = new URL(origin);
        if (origin.length <= 2048 && /^https?:\/\/[^/?#@\s\\]+\/?$/i.test(origin) && !url.username && !url.password) return null;
      } catch {
        // Invalid origins share the same field error.
      }
      return "Enter the Base URL of the MorseCode API server.";
    }
    if (
      byteLength(apiKey) > maximumApiKeyBytes(draft.provider) ||
      !apiKeyPattern.test(apiKey)
    ) {
      return "Enter a valid API key without spaces or line breaks.";
    }
    if (draft.provider === "telnyx" && publicKey !== undefined) {
      try {
        if (
          !/^[A-Za-z0-9+/]{43}=$/.test(publicKey) ||
          atob(publicKey).length !== 32
        )
          return "Enter a valid Telnyx public key (base64-encoded Ed25519 key).";
      } catch {
        return "Enter a valid Telnyx public key (base64-encoded Ed25519 key).";
      }
    }
    return null;
  }

  const { accountSid = "", authToken = "" } = draft.values;
  if (
    !twilioAccountSidPattern.test(accountSid) ||
    byteLength(authToken) < 1 ||
    byteLength(authToken) > 4_096
  ) {
    return "Enter a valid Twilio Account SID and auth token.";
  }

  return null;
}
