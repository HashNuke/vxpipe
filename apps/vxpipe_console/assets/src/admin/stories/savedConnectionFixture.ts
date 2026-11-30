import type { SetupConnection, SetupProviderId } from "../setupCatalog";

export function savedConnectionFixture(provider: SetupProviderId, settings: Record<string, string> = {}): SetupConnection {
  return {
    provider,
    status: "connected",
    credentialId: `fixture-${provider}`,
    savedFields: ["apiKey"],
    settings,
    secretHints: { apiKey: "4f2a" },
    lastValidatedAt: new Date(Date.now() - 2 * 86_400_000).toISOString(),
  };
}
