import { sipId, sipIdentity, type SipLogin } from "./sipCredentials";
import { connectionMetadata } from "./connectionMetadata";
import type { SetupConnection, SetupServiceScope } from "./setupCatalog";
import { validWebhookUrl } from "./serviceBindingsApi";
import { parseTelephonyApplications, type TelephonyApplication } from "./telephonyApplicationsApi";

export type TelnyxConnection = {
  platformApplicationId: string | null;
  credential: SetupConnection | null;
  tenantName?: string;
  platformAvailable: boolean;
  applications: TelephonyApplication[];
  sipCredentials: SipLogin[];
  webhookUrls: { platform: string; tenant: string | null };
};
const record = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);
const applicationId = (value: unknown): value is string | null => value === null || typeof value === "string" && /^[\x21-\x7e]{1,128}$/.test(value);

export function parseTelnyxConnection(value: unknown, scope: SetupServiceScope): TelnyxConnection {
  const invalid = () => new Error("Telnyx settings could not be loaded. Try again.");
  if (!record(value) || !applicationId(value.platform_application_id) || !record(value.webhook_urls) ||
      !validWebhookUrl(value.webhook_urls.platform) ||
      !(scope.kind === "platform" ? value.webhook_urls.tenant === null : validWebhookUrl(value.webhook_urls.tenant))) throw invalid();
  const tenantMetadata = value.tenant;
  if (tenantMetadata != null && (
    scope.kind !== "tenant" || !record(tenantMetadata) || tenantMetadata.key !== scope.tenantKey
    || typeof tenantMetadata.name !== "string" || !tenantMetadata.name.trim()
  )) throw invalid();
  const tenant = scope.kind === "tenant" ? scope.tenantKey : "platform";
  const { applications } = parseTelephonyApplications({ tenant: { key: tenant }, applications: value.applications, truncated: false }, tenant);
  const credential = value.credential;
  if (credential !== null && (!record(credential) || credential.provider !== "telnyx" || credential.name !== "telnyx" ||
      !["platform", "tenant"].includes(String(credential.source)) ||
      !["connected", "invalid", "unavailable"].includes(String(credential.status)) ||
      typeof credential.platform_available !== "boolean" || !Array.isArray(credential.saved_fields) ||
      !credential.saved_fields.every(field => field === "api_key" || field === "public_key"))) throw invalid();
  const saved = credential as { source: "platform" | "tenant"; status: SetupConnection["status"]; platform_available: boolean; saved_fields: string[] } | null;
  const logins = value.sip_credentials === undefined ? [] : value.sip_credentials;
  if (!Array.isArray(logins) || logins.length > 100 || !logins.every((item: unknown) => record(item) && Object.keys(item).length === 3
      && (sipIdentity(item) || (sipId(item.id) && item.username === null)) && typeof item.flows === "number" && Number.isSafeInteger(item.flows) && item.flows >= 0)
      || (logins.length && (scope.kind !== "tenant" || saved?.source !== "tenant"))) throw invalid();
  return {
    sipCredentials: logins,
    platformApplicationId: value.platform_application_id,
    tenantName: record(tenantMetadata) && typeof tenantMetadata.name === "string" ? tenantMetadata.name : undefined,
    applications,
    credential: saved && record(credential) ? { provider: "telnyx", source: saved.source, status: saved.status,
      ...connectionMetadata(credential, invalid),
      telephonyPublicKeyConfigured: saved.saved_fields.includes("public_key") } : null,
    platformAvailable: saved?.platform_available ?? false,
    webhookUrls: value.webhook_urls as TelnyxConnection["webhookUrls"],
  };
}

export function telnyxSaveError(status: number, body: unknown): string {
  const code = record(body) && record(body.error) ? body.error.code : null;
  if (status === 403) return "Your role cannot change these settings.";
  if (code === "invalid_sip_credentials") return "Check the SIP username and password. The Telnyx connection must be active with SRTP enabled.";
  if (code === "sip_trunk_not_configured") return "Ask your administrator to configure this Telnyx SIP trunk in Vxpipe.";
  if (code === "sip_credential_conflict") return "This login has changed. Reopen Telnyx settings and try again.";
  if (code === "provider_credential_in_use") return "Remove this login from all drafts and published flows first.";
  if (code === "phone_number_in_use") return "A phone number is already assigned on the shared application. Change its routing first.";
  if (code === "telephony_service_conflict") return "This application is already in use. Enter a separate application ID.";
  if (code === "telnyx_application_required") return "Enter a tenant application ID with these credentials.";
  if (code === "invalid_provider_auth") return "Check the API key and public key, then try again.";
  return "Telnyx settings could not be saved. Check the connection and try again.";
}
