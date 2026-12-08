import type { SetupConnection } from "./setupCatalog";

const fields = {
  api_key: "apiKey",
  public_key: "publicKey",
  account_sid: "accountSid",
  auth_token: "authToken",
} as const;

function credentialField(field: unknown) {
  return typeof field === "string" && Object.hasOwn(fields, field)
    ? fields[field as keyof typeof fields] : undefined;
}

const record = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

export function connectionMetadata(value: Record<string, unknown>, invalid: () => Error) {
  const { credential_id, saved_fields, settings, secret_hints, last_validated_at } = value;
  if (credential_id != null && (typeof credential_id !== "string" || !credential_id.length || credential_id.length > 128))
    throw invalid();
  if (last_validated_at != null && (typeof last_validated_at !== "string" || Number.isNaN(Date.parse(last_validated_at))))
    throw invalid();

  const result: Pick<SetupConnection, "credentialId" | "savedFields" | "settings" | "secretHints" | "lastValidatedAt"> = {
    credentialId: credential_id as string | null | undefined,
    lastValidatedAt: last_validated_at as string | null | undefined,
  };
  if (saved_fields !== undefined) {
    if (!Array.isArray(saved_fields)) throw invalid();
    result.savedFields = saved_fields.map(field => {
      const parsed = credentialField(field);
      if (!parsed) throw invalid();
      return parsed;
    });
  }
  if (settings !== undefined) {
    if (!record(settings) || Object.entries(settings).some(([name, setting]) =>
      !/^[a-z][a-z0-9_]{0,127}$/.test(name) || typeof setting !== "string" || setting.length > (name === "base_url" ? 2048 : 128)))
      throw invalid();
    result.settings = settings as Record<string, string>;
  }
  if (secret_hints !== undefined) {
    if (!record(secret_hints)) throw invalid();
    const hints: NonNullable<SetupConnection["secretHints"]> = {};
    for (const [name, hint] of Object.entries(secret_hints)) {
      const field = credentialField(name);
      if (!field || typeof hint !== "string" || !hint || [...hint].length > 4) throw invalid();
      hints[field] = hint;
    }
    result.secretHints = hints;
  }
  return result;
}
