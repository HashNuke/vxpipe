import { guardrailEvents, guardrailEventTitles } from "./guardrails";
import type { FlowPublication } from "../flowPublication";
import { catalogCapabilities } from "../modelCatalog";
import { effectiveParticipantName } from "./participant-names";
import type { FlowDefinition, SourceIssue } from "./types";
import { record } from "./validationFields";

export type IssueLocation = { nodeId: string; tab: string; field: string[]; label: string };
export type AuthoringError = { code: string; path?: string[]; reason?: string; validationErrors?: AuthoringError[] };
export type ValidationWarning = { code: string; path?: string[]; reason?: string };
export type ActionResult = { status?: number; revision?: number; publication?: FlowPublication; error?: AuthoringError; clientIssues?: SourceIssue[]; validationWarnings?: ValidationWarning[]; validationErrors?: AuthoringError[] };
export type ActionFeedback = {
  tone: "success" | "error";
  message: string;
  persistent: boolean;
  action?: "show" | "services" | "reload" | "retry";
  location?: IssueLocation | null;
  issue?: AuthoringError;
  disableSave?: boolean;
  disableAuthoring?: boolean;
  sessionExpired?: boolean;
};
const capabilityNames: Record<string, string> = {
  speech_to_text: "Speech to text",
  text_to_speech: "Text to speech", speech_to_speech: "Speech to speech", model_inference: "Model inference",
  decisions: "Decisions",
};
const participantFields: Record<string, [string, string]> = {
  type: ["prompt", "Agent type"], prompt: ["prompt", "Prompt"], prompt_mentions: ["prompt", "Prompt"],
  first_message: ["prompt", "First message"], connection: ["connection", "Connection"],
  transfer_notice: ["connection", "Private briefing"], capabilities: ["voice", "Models"],
  model_type: ["voice", "Model type"], guardrails: ["guardrails", "Guardrails"],
  transfers: ["transfers", "Transfer destinations"], transfer_history: ["transfers", "Transfer history"],
  variable_permissions: ["variables", "Section permissions"], tools: ["tools", "Tools"], while_present: ["presence", "Media"],
};
const settingsFields: Record<string, [string, string]> = {
  schema_version: ["advanced", "Schema version"], participants: ["advanced", "Agents"],
  conversation_languages: ["defaults", "Conversation languages"],
  defaults: ["defaults", "Models"], call_variables: ["variables", "Variables"],
  media_policy: ["media", "Media"], wait_sounds: ["media", "Wait sounds"],
  tool_visibility: ["advanced", "Tool visibility"], tool_visibility_overrides: ["advanced", "Tool visibility"],
  limits: ["advanced", "Call limits"], transfer_policy: ["advanced", "Transfer timeout"],
};

export function locateIssue(flowDefinition: FlowDefinition, path: string[]): IssueLocation | null {
  const [root, key, field] = path;
  const entry = flowDefinition.incoming_call?.caller ?? flowDefinition.outgoing_call?.callee ?? flowDefinition.entry_caller;
  const entryLabel = flowDefinition.outgoing_call ? "Callee" : "Caller";
  const location = (nodeId: string, tab: string, label: string): IssueLocation => ({ nodeId, tab, field: path, label });
  if (root === "name") return location("$header", "name", "Flow name");
  if (!root) return location("$settings", "advanced", "Call settings");
  if (root === "participants" && key) {
    if (key === "__entry__") return field === "while_present"
      ? location("$settings", "media", "Call settings › Record during Entry")
      : location("$settings", "connection", "Call settings › Entry");
    if (!Object.hasOwn(flowDefinition.participants, key)) return null;
    const participant = flowDefinition.participants[key]!;
    const display = effectiveParticipantName(flowDefinition, key);
    if (key === entry) {
      if (field === "connection") return location("$settings", "connection", "Call settings › Connection");
      if (field === "name") return location("$settings", "connection", `Call settings › ${entryLabel} name`);
      return location("$source", "json", `Flow JSON › ${entryLabel}`);
    }
    const role = participant.type === "agent" ? "Agent" : "Human agent";
    const title = display === role || display.startsWith(`${role} `) ? display : `${role} ${display}`;
    if (!field) return location(key, participant.type === "agent" ? "prompt" : "connection", `${title} › Key`);
    if (field === "name") return location(key, participant.type === "agent" ? "prompt" : "connection", `${title} › Name`);
    if (field === "keypad_actions") return location(key, participant.type === "human" ? "data" : "variables", `${title} › Keypad`);
    if (field === "guardrails") {
      const event = guardrailEvents.find(key => key === path[3]);
      if (event) return location(key, "guardrails", `${title} › ${guardrailEventTitles[event]}`);
    }
    if (!Object.hasOwn(participantFields, field)) return null;
    const [tab, label] = participantFields[field]!;
    if (field === "capabilities" && path[3] && !catalogCapabilities.some((kind) => kind === path[3])) return null;
    return location(key, participant.type === "human" && tab === "prompt" ? "connection" : tab, `${title} › ${field === "capabilities" && path[3] ? capabilityNames[path[3]] : label}`);
  }
  if (root === "incoming_call" || root === "outgoing_call") {
    if (root === "incoming_call" && key === "phone_handler") return location("$settings", "connection", field === "fallback" ? "Call settings › If unanswered" : "Call settings › Handled by");
    if (key === "ring_timeout_ms") return location("$settings", "connection", "Call settings › Ring timeout");
    if (key && !["caller", "callee", "handled_by"].includes(key)) return null;
    return location("$settings", "connection", `Call settings › ${key === "handled_by" ? "Handled by" : "Connection"}`);
  }
  if (!Object.hasOwn(settingsFields, root)) return null;
  const [tab, label] = settingsFields[root]!;
  if (root === "defaults" && key === "capabilities" && field) {
    if (!Object.hasOwn(capabilityNames, field)) return null;
    return location("$settings", tab, `Call settings › ${capabilityNames[field]}`);
  }
  return location("$settings", tab, `Call settings › ${label}`);
}

export function actionOutcome(flowDefinition: FlowDefinition, action: "save" | "publish", result: ActionResult): ActionFeedback {
  const verb = action === "save" ? "saving" : "publishing";
  if (result.clientIssues?.length) {
    const issue = result.clientIssues[0]!;
    return { tone: "error", persistent: true, message: `Fix ${result.clientIssues.length} ${result.clientIssues.length === 1 ? "issue" : "issues"} before ${verb}`, action: "show", issue, location: locateIssue(flowDefinition, issue.path) };
  }
  if (result.status && result.status >= 200 && result.status < 300) {
    const recordingWarning = result.validationWarnings?.find((warning) => warning.code === "recording_unavailable");
    if (recordingWarning) {
      const published = action === "publish" && result.publication?.version ? `Version ${result.publication.version} published` : action === "save" ? "Draft saved" : "Published";
      return {
        tone: "success",
        persistent: true,
        message: `${published} — recording requested but this installation cannot record new calls. The call will proceed without being recorded.`,
      };
    }
    return {
      tone: "success", persistent: false, message: action === "save" ? "Draft saved" : result.publication?.version ? `Version ${result.publication.version} published` : "Published",
    };
  }
  const error = result.error;
  const path = error?.path ?? [];
  const location = error?.path ? locateIssue(flowDefinition, path) : null;
  const failure = (message: string, next?: ActionFeedback["action"], extra?: Partial<ActionFeedback>): ActionFeedback => ({ tone: "error", persistent: true, message, action: next, ...extra });
  const placed = { issue: error, location };
  if (result.status === 401) return failure("Your session expired. Changes in this tab are kept until you leave the page", undefined, { sessionExpired: true });
  switch (error?.code) {
    case "phone_number_in_use":
      return failure("This phone number is already assigned to another published flow. Choose a different number.");
    case "invalid_flow":
    case "unsupported_call_plan":
    case "flow_not_publishable":
    case "missing_model_selection":
    case "caller_id_required":
    case "caller_id_invalid":
    case "caller_id_incoming_unavailable":
    case "caller_id_not_in_inventory":
      return failure(`Couldn't ${action}: ${location ? `${location.label} ` : ""}${error.reason || "The flow could not be validated."}`, "show", placed);
    case "provider_credential_unavailable":
      return failure(`No usable ${selectionName(flowDefinition, path, "provider") ?? "selected provider"} credential for this tenant`, "services", placed);
    case "provider_service_forbidden":
      return failure(`This tenant can't use ${selectionName(flowDefinition, path, "provider") ?? "selected provider"}`, "services", placed);
    case "telephony_caller_id_missing":
      return failure(`${selectionName(flowDefinition, path, "service") ?? "Selected phone service"} has no outbound caller ID number`, "services", placed);
    case "invalid_telephony_route":
      return failure(`The phone number isn't routable through ${selectionName(flowDefinition, path, "service") ?? "the selected phone service"}`, "show", placed);
    case "private_flow_material":
      return failure(`Remove credentials or secrets from ${location?.label ?? "the flow"}`, "show", placed);
    case "revision_conflict":
      return failure("This flow changed while saving. Reload to see the latest revision", "reload");
    case "flow_not_found":
      return failure("This flow no longer exists", undefined, { disableSave: true });
    case "authoring_forbidden":
      return failure("You don't have permission to change flows", undefined, { disableAuthoring: true });
    case "invalid_request":
      return failure(`Couldn't ${action}: the editor sent an invalid request`);
    default:
      return failure(`Couldn't ${action}. Try again`, "retry");
  }
}

function selectionName(flowDefinition: FlowDefinition, path: string[], name: "provider" | "service"): string | undefined {
  let value: unknown = flowDefinition;
  for (const part of path) {
    if (!record(value)) return undefined;
    if (typeof value[name] === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(value[name])) return value[name];
    if (!Object.hasOwn(value, part)) return undefined;
    value = value[part];
  }
  if (record(value) && typeof value[name] === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(value[name])) return value[name];
  return undefined;
}
