import type { TenantSummary } from "./tenantTypes";
import type { OnboardingSample } from "./onboardingTypes";
import type { FlowSummary, TenantContext } from "./flowTypes";
import type { CallDirectoryItem, FlowContext } from "./callTypes";
import type {
  CredentialPreview,
  ServiceInventoryItem,
  ServiceProvider,
} from "./serviceTypes";

export type TenantDirectoryPage = {
  tenants: TenantSummary[];
  pagination: {
    page: number;
    pageSize: number;
    total: number;
    totalPages: number;
  };
};

export type FlowDirectoryPage = {
  tenant: TenantContext;
  flows: FlowSummary[];
  pagination: TenantDirectoryPage["pagination"];
};

export type CallDirectoryPage = {
  tenant: TenantContext;
  flows: Array<Pick<FlowContext, "id" | "name">>;
  flowsTruncated: boolean;
  selectedFlowId: string | null;
  calls: CallDirectoryItem[];
  pagination: TenantDirectoryPage["pagination"];
};

export type ServiceDirectory = {
  morseProviderEnabled?: boolean;
  tenant: TenantContext;
  services: ServiceInventoryItem[];
  truncated: boolean;
};

export function parseDemoTenant(value: unknown): TenantSummary {
  if (!isRecord(value) || !exactKeys(value, ["tenant"])) {
    throw invalidDemoTenantResponse();
  }

  try {
    return parseTenant(value.tenant);
  } catch {
    throw invalidDemoTenantResponse();
  }
}

export function parseInstalledSamples(value: unknown): OnboardingSample[] {
  if (!isRecord(value) || !exactKeys(value, ["samples"]) || !Array.isArray(value.samples)) {
    throw invalidSampleInstallationResponse();
  }

  return value.samples.map((sample) => {
    if (
      !isRecord(sample) ||
      !(
        exactKeys(sample, ["id", "name", "status"]) ||
        exactKeys(sample, ["id", "name", "status", "revision"])
      ) ||
      typeof sample.id !== "string" ||
      sample.id.length === 0 ||
      typeof sample.name !== "string" ||
      sample.name.length === 0 ||
      !member(sample.status, ["installed", "failed", "conflict"]) ||
      ("revision" in sample && !isPositiveInteger(sample.revision))
    ) {
      throw invalidSampleInstallationResponse();
    }

    return {
      id: sample.id,
      name: sample.name,
      status: sample.status === "installed" ? "installed" : "failed",
    };
  });
}

export function parseTenantPage(value: unknown): TenantDirectoryPage {
  if (
    !isRecord(value) ||
    !Array.isArray(value.items) ||
    !isRecord(value.pagination)
  ) {
    throw invalidResponse();
  }

  const tenants = value.items.map((item: unknown) => {
    if (!isRecord(item) || typeof item.tenant_key !== "string") throw invalidResponse();
    return parseTenant({ ...item, key: item.tenant_key });
  });
  const {
    page,
    page_size: pageSize,
    total,
    total_pages: totalPages,
  } = value.pagination;

  if (
    !isPositiveInteger(page) ||
    !isPositiveInteger(pageSize) ||
    !isNonNegativeInteger(total) ||
    !isNonNegativeInteger(totalPages) ||
    totalPages !== Math.ceil(total / pageSize) ||
    page > Math.max(totalPages, 1) ||
    tenants.length !== expectedPageLength(page, pageSize, total)
  ) {
    throw invalidResponse();
  }

  return { tenants, pagination: { page, pageSize, total, totalPages } };
}

export function parseFlowPage(value: unknown): FlowDirectoryPage {
  if (
    !isRecord(value) ||
    !isRecord(value.tenant) ||
    !Array.isArray(value.flows) ||
    !isRecord(value.pagination) ||
    typeof value.tenant.key !== "string" ||
    value.tenant.key.length === 0 ||
    typeof value.tenant.name !== "string" ||
    value.tenant.name.length === 0
  ) {
    throw invalidFlowResponse();
  }

  const flows = value.flows.map(parseFlow);
  const {
    page,
    page_size: pageSize,
    total,
    total_pages: totalPages,
  } = value.pagination;

  if (!validPagination(page, pageSize, total, totalPages, flows.length)) {
    throw invalidFlowResponse();
  }

  return {
    tenant: parseTenantContext(value.tenant),
    flows,
    pagination: {
      page: Number(page),
      pageSize: Number(pageSize),
      total: Number(total),
      totalPages: Number(totalPages),
    },
  };
}

export function parseCallDirectoryItem(value: unknown): CallDirectoryItem {
  return parseCall(value);
}

export function parseCallPage(value: unknown): CallDirectoryPage {
  if (
    !isRecord(value) ||
    !isRecord(value.tenant) ||
    !Array.isArray(value.flows) ||
    !Array.isArray(value.calls) ||
    !isRecord(value.pagination) ||
    typeof value.flows_truncated !== "boolean" ||
    typeof value.tenant.key !== "string" ||
    value.tenant.key.length === 0 ||
    typeof value.tenant.name !== "string" ||
    value.tenant.name.length === 0
  ) {
    throw invalidCallResponse();
  }

  const flows = value.flows.map(parseFlowOption);
  const selectedFlowId = value.selected_flow_id;

  if (
    !(
      selectedFlowId === null ||
      (typeof selectedFlowId === "string" &&
        selectedFlowId.length > 0 &&
        flows.some(({ id }) => id === selectedFlowId))
    )
  ) {
    throw invalidCallResponse();
  }

  const calls = value.calls.map(parseCall);

  if (
    selectedFlowId !== null &&
    calls.some(({ flowId }) => flowId !== selectedFlowId)
  ) {
    throw invalidCallResponse();
  }

  const {
    page,
    page_size: pageSize,
    total,
    total_pages: totalPages,
  } = value.pagination;

  if (!validPagination(page, pageSize, total, totalPages, calls.length)) {
    throw invalidCallResponse();
  }

  return {
    tenant: parseTenantContext(value.tenant),
    flows,
    flowsTruncated: value.flows_truncated,
    selectedFlowId,
    calls,
    pagination: {
      page: Number(page),
      pageSize: Number(pageSize),
      total: Number(total),
      totalPages: Number(totalPages),
    },
  };
}

export function parseServiceDirectory(value: unknown): ServiceDirectory {
  if (
    !isRecord(value) ||
    !exactKeys(value, [
      "tenant",
      "credentials",
      ...(value.morse_provider_enabled === undefined ? [] : ["morse_provider_enabled"]),
      "telephony_services",
      "truncated",
    ]) ||
    !isRecord(value.tenant) ||
    !exactKeys(value.tenant, value.tenant.timezone === undefined ? ["key", "name"] : ["key", "name", "timezone"]) ||
    typeof value.tenant.key !== "string" ||
    value.tenant.key.length === 0 ||
    typeof value.tenant.name !== "string" ||
    value.tenant.name.length === 0 ||
    (value.morse_provider_enabled !== undefined && typeof value.morse_provider_enabled !== "boolean") ||
    !Array.isArray(value.credentials) ||
    !Array.isArray(value.telephony_services) ||
    typeof value.truncated !== "boolean"
  ) {
    throw invalidServiceResponse();
  }

  const truncated = value.truncated;
  const credentials = value.credentials.map(parseCredentialMetadata);
  const telephonyServices = value.telephony_services.map(
    parseTelephonyMetadata,
  );
  const credentialsById = new Map(
    credentials.map((credential) => [credential.id, credential]),
  );

  if (
    new Set(credentials.map(({ id }) => id)).size !== credentials.length ||
    new Set(telephonyServices.map(({ id }) => id)).size !==
      telephonyServices.length ||
    telephonyServices.some((service) => {
      const credential = credentialsById.get(service.credentialId);
      return !credential || credential.provider !== service.provider;
    })
  ) {
    throw invalidServiceResponse();
  }

  const services = credentials
    .filter(({ status }) => status === "active")
    .map(credentialInventory);

  return {
    tenant: parseTenantContext(value.tenant),
    services,
    ...(value.morse_provider_enabled ? { morseProviderEnabled: true } : {}),
    truncated,
  };
}

export function parseCreatedCredential(value: unknown): ServiceInventoryItem {
  if (!isRecord(value) || !exactKeys(value, ["credential"])) {
    throw invalidCredentialResponse();
  }

  let credential: CredentialMetadata;
  try {
    credential = parseCredentialMetadata(value.credential);
  } catch {
    throw invalidCredentialResponse();
  }
  if (credential.status !== "active") throw invalidCredentialResponse();
  return credentialInventory(credential);
}

type CredentialMetadata = {
  id: string;
  provider: ServiceProvider;
  name: string;
  updatedAt: string;
  lastValidatedAt: string | null;
  authKind: "api_key" | "account_sid_auth_token";
  status: "active" | "revoked";
  credentialPreview: CredentialPreview[];
};

type TelephonyMetadata = {
  id: string;
  name: string;
  provider: "telnyx" | "twilio";
  providerConnectionId: string;
  credentialId: string;
  outboundNumber: string | null;
};

function parseCredentialMetadata(value: unknown): CredentialMetadata {
  if (
    !isRecord(value) ||
    !exactKeys(value, [
      "id",
      "provider",
      "name",
      "auth_kind",
      "status",
      "credential_preview",
      "last_validated_at",
      "created_at",
      "updated_at",
    ]) ||
    typeof value.id !== "string" ||
    value.id.length === 0 ||
    !member(value.provider, [
      "google",
      "jev",
      "openai",
      "vertex_ai",
      "zenmux",
      "mistral",
      "deepseek",
      "openrouter",
      "fireworks",
      "soniox",
      "inworld",
      "sarvam",
      "assemblyai",
      "minimax",
      "cartesia",
      "fish_audio",
      "elevenlabs",
      "morse_code_api",
      "deepgram",
      "rime",
      "telnyx",
      "twilio",
    ]) ||
    typeof value.name !== "string" ||
    value.name.length === 0 ||
    !member(value.status, ["active", "revoked"]) ||
    !Array.isArray(value.credential_preview) ||
    !(value.last_validated_at === null || validTimestamp(value.last_validated_at)) ||
    !validTimestamp(value.created_at) ||
    !validTimestamp(value.updated_at) ||
    !(
      (value.provider === "twilio" &&
        value.auth_kind === "account_sid_auth_token") ||
      (value.provider !== "twilio" && value.auth_kind === "api_key")
    )
  ) {
    throw invalidServiceResponse();
  }

  return {
    id: value.id,
    provider: value.provider,
    name: value.name,
    updatedAt: value.updated_at,
    lastValidatedAt: value.last_validated_at,
    authKind: value.auth_kind,
    status: value.status,
    credentialPreview: value.credential_preview.map(parseCredentialPreview),
  };
}

function parseCredentialPreview(value: unknown): CredentialPreview {
  if (
    !isRecord(value) ||
    typeof value.label !== "string" ||
    value.label.length === 0 ||
    !member(value.format, ["last_four", "masked"])
  ) {
    throw invalidServiceResponse();
  }

  if (value.format === "masked" && exactKeys(value, ["label", "format"])) {
    return { label: value.label, format: "masked" };
  }

  if (
    value.format === "last_four" &&
    exactKeys(value, ["label", "format", "last_four"]) &&
    typeof value.last_four === "string" &&
    value.last_four.length === 4
  ) {
    return {
      label: value.label,
      format: "last_four",
      lastFour: value.last_four,
    };
  }

  throw invalidServiceResponse();
}

function parseTelephonyMetadata(value: unknown): TelephonyMetadata {
  if (
    !isRecord(value) ||
    !exactKeys(value, [
      "id",
      "name",
      "provider",
      "provider_connection_id",
      "credential_id",
      "outbound_number",
    ]) ||
    typeof value.id !== "string" ||
    value.id.length === 0 ||
    typeof value.name !== "string" ||
    value.name.length === 0 ||
    !member(value.provider, ["telnyx", "twilio"]) ||
    typeof value.provider_connection_id !== "string" ||
    value.provider_connection_id.length === 0 ||
    typeof value.credential_id !== "string" ||
    value.credential_id.length === 0 ||
    !(
      value.outbound_number === null ||
      typeof value.outbound_number === "string"
    )
  ) {
    throw invalidServiceResponse();
  }

  return {
    id: value.id,
    name: value.name,
    provider: value.provider,
    providerConnectionId: value.provider_connection_id,
    credentialId: value.credential_id,
    outboundNumber: value.outbound_number,
  };
}

function credentialInventory(
  credential: CredentialMetadata,
): ServiceInventoryItem {
  return {
    id: credential.id,
    credentialId: credential.id,
    name: providerLabel(credential.provider),
    provider: credential.provider,
    credentialName: credential.name,
    credentialPreview: credential.credentialPreview,
    lastValidatedAt: credential.lastValidatedAt,
    updatedAt: credential.updatedAt,
  };
}

function providerLabel(provider: ServiceProvider) {
  return {
    rime: "Rime",
    soniox: "Soniox",
    inworld: "Inworld",
    sarvam: "Sarvam",
    assemblyai: "AssemblyAI",
    minimax: "MiniMax",
    cartesia: "Cartesia",
    fish_audio: "Fish Audio",
    elevenlabs: "ElevenLabs",
    morse_code_api: "MorseCode API",
    google: "Google AI Studio",
    jev: "TypeSafe",
    openai: "OpenAI",
    vertex_ai: "Google Vertex AI",
    zenmux: "ZenMux",
    mistral: "Mistral",
    deepseek: "DeepSeek",
    openrouter: "OpenRouter",
    fireworks: "Fireworks AI",
    deepgram: "Deepgram",
    telnyx: "Telnyx",
    twilio: "Twilio",
  }[provider];
}

function parseFlowOption(
  value: unknown,
): Pick<FlowContext, "id" | "name"> {
  if (
    !isRecord(value) ||
    typeof value.id !== "string" ||
    value.id.length === 0 ||
    !(
      value.name === null ||
      (typeof value.name === "string" && value.name.length > 0)
    )
  ) {
    throw invalidCallResponse();
  }

  return { id: value.id, name: value.name };
}

function parseCall(value: unknown): CallDirectoryItem {
  if (isRecord(value) && !Object.hasOwn(value, "direction") && !Object.hasOwn(value, "phone_number")) {
    value = { ...value, direction: "unknown", phone_number: null };
  }
  if (
    !isRecord(value) ||
    !exactKeys(value, [
      "id",
      "flow_id",
      "flow_name",
      "flow_revision",
      "state",
      "direction",
      "phone_number",
      ...(Object.hasOwn(value, "local_account_name") ? ["local_account_name", "local_extension"] : []),
      "created_at",
      ...(Object.hasOwn(value, "duration_ms") ? ["duration_ms"] : []),
    ]) ||
    (Object.hasOwn(value,"local_account_name") && (
      typeof value.local_account_name !== "string" || value.local_account_name.length === 0 ||
      !(value.local_extension === null || (typeof value.local_extension === "string" && /^[0-9]+$/.test(value.local_extension)))
    )) ||
    typeof value.id !== "string" ||
    value.id.length === 0 ||
    typeof value.flow_id !== "string" ||
    value.flow_id.length === 0 ||
    !(
      value.flow_name === null ||
      (typeof value.flow_name === "string" &&
        value.flow_name.length > 0)
    ) ||
    !isPositiveInteger(value.flow_revision) ||
    !member(value.state, ["ongoing", "ended"]) ||
    !member(value.direction, ["incoming", "outgoing", "web", "unknown"]) ||
    !(
      value.phone_number === null ||
      (typeof value.phone_number === "string" && value.phone_number.length > 0)
    ) ||
    !(value.duration_ms == null || (typeof value.duration_ms === "number" && Number.isSafeInteger(value.duration_ms) && value.duration_ms >= 0)) ||
    !validTimestamp(value.created_at)
  ) {
    throw invalidCallResponse();
  }

  return {
    id: value.id,
    flowId: value.flow_id,
    flowName: value.flow_name,
    flowRevision: value.flow_revision,
    state: value.state,
    direction: value.direction,
    phoneNumber: value.phone_number,
    ...(typeof value.local_account_name === "string" && {
      localAccountName: value.local_account_name, localExtension:value.local_extension as string | null,
    }),
    createdAt: value.created_at,
    ...(Object.hasOwn(value, "duration_ms") ? { durationMs: value.duration_ms as number | null } : {}),
  };
}

function parseTenantContext(value: unknown): TenantContext {
  if (
    !isRecord(value) ||
    typeof value.key !== "string" ||
    value.key.length === 0 ||
    typeof value.name !== "string" ||
    value.name.length === 0
  ) {
    throw invalidCallResponse();
  }

  return {
    key: value.key,
    name: value.name,
    timezone:
      typeof value.timezone === "string" && value.timezone.length > 0
        ? value.timezone
        : "UTC",
  };
}

function parseFlow(value: unknown): FlowSummary {
  if (
    !isRecord(value) ||
    typeof value.id !== "string" ||
    value.id.length === 0 ||
    !(
      value.name === null ||
      (typeof value.name === "string" && value.name.length > 0)
    ) ||
    !isPositiveInteger(value.latest_revision) ||
    (value.published_version !== undefined && !(value.published_version === null || isPositiveInteger(value.published_version))) ||
    (value.unpublished_changes !== undefined && typeof value.unpublished_changes !== "boolean") ||
    !(
      value.published_revision === null ||
      (isPositiveInteger(value.published_revision) &&
        value.published_revision <= value.latest_revision)
    ) ||
    !isNonNegativeInteger(value.call_count) ||
    typeof value.updated_at !== "string" ||
    Number.isNaN(Date.parse(value.updated_at))
  ) {
    throw invalidFlowResponse();
  }

  return {
    id: value.id,
    name: value.name,
    latestRevision: value.latest_revision,
    publishedRevision: value.published_revision,
    ...(value.published_version !== undefined ? { publishedVersion: value.published_version as number | null } : {}),
    ...(typeof value.unpublished_changes === "boolean" ? { unpublishedChanges: value.unpublished_changes } : {}),
    callCount: value.call_count,
    updatedAt: value.updated_at,
  };
}

function expectedPageLength(page: number, pageSize: number, total: number) {
  if (total === 0) return 0;
  return Math.min(pageSize, total - (page - 1) * pageSize);
}

function validPagination(
  page: unknown,
  pageSize: unknown,
  total: unknown,
  totalPages: unknown,
  itemCount: number,
) {
  return (
    isPositiveInteger(page) &&
    isPositiveInteger(pageSize) &&
    isNonNegativeInteger(total) &&
    isNonNegativeInteger(totalPages) &&
    totalPages === Math.ceil(total / pageSize) &&
    page <= Math.max(totalPages, 1) &&
    itemCount === expectedPageLength(page, pageSize, total)
  );
}

function parseTenant(value: unknown): TenantSummary {
  if (
    !isRecord(value) ||
    typeof value.key !== "string" ||
    value.key.length === 0 ||
    typeof value.name !== "string" ||
    value.name.length === 0 ||
    typeof value.created_at !== "string" ||
    Number.isNaN(Date.parse(value.created_at))
  ) {
    throw invalidResponse();
  }

  return { key: value.key, name: value.name, createdAt: value.created_at,
    ...(typeof value.timezone === "string" ? { timezone: value.timezone } : {}),
    ...(typeof value.can_setup === "boolean" ? { canSetup: value.can_setup } : {}),
    ...(typeof value.can_edit === "boolean" ? { canEdit: value.can_edit as boolean } : {}) };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function exactKeys(value: Record<string, unknown>, expected: string[]) {
  const actual = Object.keys(value).sort();
  const sortedExpected = [...expected].sort();
  return (
    actual.length === sortedExpected.length &&
    actual.every((key, index) => key === sortedExpected[index])
  );
}

function isPositiveInteger(value: unknown): value is number {
  return Number.isInteger(value) && Number(value) > 0;
}

function isNonNegativeInteger(value: unknown): value is number {
  return Number.isInteger(value) && Number(value) >= 0;
}

function validTimestamp(value: unknown): value is string {
  return typeof value === "string" && !Number.isNaN(Date.parse(value));
}

function member<T extends string>(
  value: unknown,
  values: readonly T[],
): value is T {
  return typeof value === "string" && values.includes(value as T);
}

function invalidResponse() {
  return new Error("Invalid tenant directory response");
}

function invalidDemoTenantResponse() {
  return new Error("Invalid demo tenant response");
}

function invalidSampleInstallationResponse() {
  return new Error("Invalid sample installation response");
}

function invalidFlowResponse() {
  return new Error("Invalid flow directory response");
}

function invalidCallResponse() {
  return new Error("Invalid call directory response");
}

function invalidServiceResponse() {
  return new Error("Invalid service directory response");
}

function invalidCredentialResponse() {
  return new Error("Invalid credential response");
}
