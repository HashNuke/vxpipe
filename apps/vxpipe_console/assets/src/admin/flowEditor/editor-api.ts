import { sipIdentity } from "../sipCredentials";
import { hasUnsavedQuestions, savedIdsMatch } from "./saved-question-ids";
import { parseFlowPublication } from "../flowPublication";
import { parseSourceJson, stringifySourceJson } from "./source-json";
import type { EditorSnapshot } from "./editor-state";
import type { AuthoringError } from "./errorPresentation";
import { createWebhookClient, isWebhook } from "./webhook-client";
import type { AvailableTool, EditorLookups, PhoneNumberPage } from "./inspectorTypes";
import { parseSource } from "./source";
import type { ExecuteEditorRequest } from "./use-editor";
import { record } from "./validationFields";
import { parseInlineVoiceSummaries } from "./voice-summaries";

export type EditorFetch = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;
export class EditorReadError extends Error {
  constructor(public readonly status: number) { super("The editor resource could not be loaded."); }
}
const revision = (value: unknown): value is number => Number.isSafeInteger(value) && (value as number) > 0;
const names = (value: unknown): value is string[] => Array.isArray(value) && value.every((item) => typeof item === "string");
function decodeValidationErrors(value: unknown): AuthoringError[] | undefined {
  if (!Array.isArray(value)) return undefined;
  const decoded = value.flatMap((item: unknown) => {
    if (!record(item) || typeof item.code !== "string") return [];
    return [{
      code: item.code,
      ...(names(item.path) ? { path: item.path } : {}),
      ...(typeof item.reason === "string" ? { reason: item.reason } : {}),
    }];
  });
  return decoded.length ? decoded : undefined;
}
const availableTool = (value: unknown): value is AvailableTool => record(value) &&
  ["host", "platform", "mcp"].includes(value.type as string) && typeof value.tool === "string" &&
  (value.registered_name === undefined || typeof value.registered_name === "string") &&
  typeof value.description === "string" && (value.type !== "mcp" || typeof value.integration === "string");

export function createEditorApi(tenant: string, csrf: string, fetch: EditorFetch) {
  const base = `/api/tenants/${encodeURIComponent(tenant)}`;
  const browserBase = `/admin/api/tenants/${encodeURIComponent(tenant)}`;
  const flowPath = (id: string) => `${base}/flows/${encodeURIComponent(id)}`;
  const options = (signal: AbortSignal): RequestInit => ({ signal, credentials: "same-origin", cache: "no-store", headers: { accept: "application/json" } });
  async function get(path: string, signal: AbortSignal): Promise<Record<string, unknown>> {
    const response = await fetch(path, options(signal));
    if (!response.ok) throw new EditorReadError(response.status);
    const body: unknown = parseSourceJson(await response.text());
    if (!record(body)) throw new Error("Invalid editor response");
    return body;
  }
  async function read(id: string, signal: AbortSignal, requestedRevision?: number): Promise<EditorSnapshot> {
    const body = await get(flowPath(id) + (requestedRevision === undefined ? "" : `?revision=${requestedRevision}`), signal);
    const saved = body.flow;
    if (!record(saved) || saved.flow_id !== id || !revision(saved.revision) || !revision(saved.latest_revision) ||
      !(saved.published_revision === null || revision(saved.published_revision))) throw new Error("Invalid saved revision");
    const document = parseSource(stringifySourceJson(saved.flow_definition)!);
    if (Number.isSafeInteger(saved.participant_key_floor) && Number(saved.participant_key_floor) > 0) {
      document.participantKeyFloor = Number(saved.participant_key_floor);
    }
    if (requestedRevision !== undefined) {
      document.readOnly = true;
      document.notice = `Viewing revision ${saved.revision}. This saved revision is read-only.`;
    }
    const publication = parseFlowPublication(saved.publication);
    const validationErrors = decodeValidationErrors(saved.validation_errors);
    return { document, voiceSummaries: parseInlineVoiceSummaries(saved.voice_summaries),
      saved: { flowId: id, revision: saved.revision, publishedRevision: saved.published_revision, ...(publication ? { publication } : {}) },
      ...(validationErrors?.length ? { validationErrors } : {}) };
  }
  const execute: ExecuteEditorRequest = async (request, signal) => {
    const writes = `/api/tenants/${encodeURIComponent(tenant)}/flows`;
    const target = request.flowId ? `${writes}/${encodeURIComponent(request.flowId)}` : writes;
    const path = request.action === "publish"
      ? `${target}/revisions/${request.revision}/publish`
      : target;
    const payload = request.action === "publish" ? {} : {
      flow_definition: request.flowDefinition,
      // Modern editor marker: this browser understands typed prompt mentions
      // (qualified participant/tool bindings). Older browsers omit it, so the
      // server can fail their saves closed over typed predecessors.
      prompt_mentions_version: 1,
      ...(request.action === "save" && request.participantRenames && Object.keys(request.participantRenames).length
        ? { participant_renames: request.participantRenames }
        : {}),
      ...(request.action === "save" && request.flowId && revision(request.revision)
        ? { base_revision: request.revision }
        : {}),
    };
    const response = await fetch(path, { ...options(signal), method: request.action === "save" && request.flowId ? "PUT" : "POST",
      headers: { accept: "application/json", "content-type": "application/json", "x-csrf-token": csrf },
      body: stringifySourceJson(payload) });
    // A gateway may return an HTML login/error page. Preserve the HTTP outcome.
    const body: unknown = await response.text().then(parseSourceJson).catch(() => undefined);
    if (!response.ok) {
      const value = record(body) ? body.error : undefined;
      const validationErrors = record(value) ? decodeValidationErrors(value.validation_errors) : undefined;
      const error: AuthoringError | undefined = record(value) && typeof value.code === "string" ? {
        code: value.code,
        ...(names(value.path) ? { path: value.path } : {}),
        ...(typeof value.reason === "string" ? { reason: value.reason } : {}),
        ...(validationErrors?.length ? { validationErrors } : {}),
      } : undefined;
      return { status: response.status, ...(error ? { error } : {}) };
    }
    const saved = record(body) ? body.flow : undefined;
    if (!record(saved) || typeof saved.flow_id !== "string" || !saved.flow_id || !revision(saved.revision)) throw new Error("Invalid saved revision");
    const publication = parseFlowPublication(saved.publication);
    const validationWarnings = Array.isArray(saved.validation_warnings)
      ? saved.validation_warnings.filter((warning: unknown) =>
          record(warning) && typeof warning.code === "string")
      : undefined;
    const validationErrors = decodeValidationErrors(saved.validation_errors);
    let savedSource;
    let questionIdsUnavailable = false;
    if (request.action === "save" && hasUnsavedQuestions(request.flowDefinition)) {
      try {
        const flowDefinition = record(saved.flow_definition) ? parseSource(stringifySourceJson(saved.flow_definition)!).flowDefinition
          : (await read(saved.flow_id, signal, saved.revision)).document.flowDefinition;
        if (savedIdsMatch(request.flowDefinition, flowDefinition)) savedSource = flowDefinition;
        else questionIdsUnavailable = true;
      } catch {
        // The write committed even if its revision cannot be read back.
        questionIdsUnavailable = true;
      }
    }
    return { status: response.status, flowId: saved.flow_id, revision: saved.revision, ...(savedSource ? { savedSource } : {}), ...(questionIdsUnavailable ? { questionIdsUnavailable } : {}), ...(publication ? { publication } : {}), ...(validationWarnings ? { validationWarnings } : {}), ...(validationErrors?.length ? { validationErrors } : {}) };
  };
  async function lookups(signal: AbortSignal): Promise<EditorLookups> {
    const value = await get(`${browserBase}/flow-editor-lookups`, signal);
    if (!record(value.credential_names) || !Object.values(value.credential_names).every(names) || !names(value.mcp_integrations) ||
      !Array.isArray(value.telephony_services) || !value.telephony_services.every((service) => record(service) && typeof service.key === "string" && typeof service.name === "string" &&
        (service.sip_credentials === undefined || (service.provider === "telnyx" && Array.isArray(service.sip_credentials)
          && service.sip_credentials.every((entry: unknown) => record(entry) && Object.keys(entry).length === 3 && sipIdentity(entry)
            && typeof entry.service === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(entry.service)))))) throw new Error("Invalid editor lookups");
    const accounts = value.asterisk_accounts ?? [];
    if (!Array.isArray(accounts) || !accounts.every(account => record(account) && typeof account.name === "string" &&
        typeof account.id === "string" && account.service === "asterisk_" + account.id &&
        (account.extension === null || typeof account.extension === "string"))) throw new Error("Invalid SIP accounts");
    const labels = value.mcp_integration_labels;
    if (labels !== undefined && (!record(labels) || !Object.values(labels).every((label) => typeof label === "string"))) throw new Error("Invalid MCP integration labels");
    const catalog = value.tool_catalog;
    if (!record(catalog) || !Array.isArray(catalog.tools) || !catalog.tools.every(availableTool) || typeof catalog.mcp_available !== "boolean") throw new Error("Invalid tool catalog");
    return { asteriskAccounts: accounts, credentialNames: value.credential_names as Record<string, string[]>, telephonyServices: value.telephony_services, mcpIntegrations: value.mcp_integrations,
      toolCatalog: { ...(Array.isArray(catalog.destinations) && catalog.destinations.every(isWebhook) ? { webhooks: createWebhookClient(tenant, csrf, fetch, catalog.destinations) } : {}), tools: catalog.tools, mcpAvailable: catalog.mcp_available, ...(labels ? { integrationLabels: labels as Record<string, string> } : {}) } };
  }
  async function phoneNumbers(service: string, search: string, page: string | null, signal: AbortSignal, flowId?: string): Promise<PhoneNumberPage> {
    const query = new URLSearchParams({ search });
    if (page) query.set("page", page);
    if (flowId) query.set("flow_id", flowId);
    const value = await get(`${base}/telephony-services/${encodeURIComponent(service)}/numbers?${query}`, signal);
    if (!Array.isArray(value.numbers) || value.numbers.length > 50 || !value.numbers.every((item) => record(item) && typeof item.id === "string" && typeof item.number === "string" && typeof item.name === "string" && typeof item.available === "boolean" && names(item.assigned_to)) || !(value.next_page === null || typeof value.next_page === "string")) throw new Error("Invalid phone number inventory");
    return { numbers: value.numbers.map((item) => ({ id: item.id, number: item.number, name: item.name, available: item.available, assignedTo: item.assigned_to })), nextPage: value.next_page };
  }
  return { read, execute, lookups, phoneNumbers };
}
