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

export function validateCredentialDraft(draft: CredentialDraft): string | null {
  if (draft.name !== undefined && !/^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/.test(draft.name))
    return "Start the service name with a letter or number. Use up to 128 letters, numbers, underscores, or hyphens.";
  if ("apiKey" in draft.values) {
    const { region } = draft.values;
    const choices = credentialRegions[draft.provider];
    if (choices && !choices.some(({ value }) => value === region)) {
      return draft.provider === "soniox" ? "Select the project region." : "Select a region.";
    }
    if (draft.provider === "morse_code_api") {
      return byteLength(draft.values.apiKey) <= 8_192 && draft.values.apiKey.trim() !== "" && /^[\x20-\x7E]+$/.test(draft.values.apiKey)
        ? null
        : "Enter a nonempty compatibility key using printable ASCII characters.";
    }
    if (
      byteLength(draft.values.apiKey) > maximumApiKeyBytes(draft.provider) ||
      !apiKeyPattern.test(draft.values.apiKey)
    ) {
      return "Enter a valid API key without spaces or line breaks.";
    }
    if (draft.provider === "telnyx" && draft.values.publicKey !== undefined) {
      try {
        if (
          !/^[A-Za-z0-9+/]{43}=$/.test(draft.values.publicKey) ||
          atob(draft.values.publicKey).length !== 32
        )
          return "Enter a valid Telnyx public key (base64-encoded Ed25519 key).";
      } catch {
        return "Enter a valid Telnyx public key (base64-encoded Ed25519 key).";
      }
    }
    return null;
  }

  if (
    !twilioAccountSidPattern.test(draft.values.accountSid) ||
    byteLength(draft.values.authToken) < 1 ||
    byteLength(draft.values.authToken) > 4_096
  ) {
    return "Enter a valid Twilio Account SID and auth token.";
  }

  return null;
}
