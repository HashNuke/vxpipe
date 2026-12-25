import { catalogCapabilities } from "../modelCatalog";
import { Fields, record, type ObjectValue } from "./validationFields";
import { needsBriefing } from "./briefing-required";
import type { FlowDefinition } from "./types";

export function validatePolicies(fields: Fields, flowDefinition: ObjectValue, participants: ObjectValue): void {
  const defaults = fields.object(flowDefinition.defaults ?? {}, ["defaults"], ["model_type", "capabilities"]);
  fields.enumeration(defaults.model_type, ["defaults", "model_type"], ["llm", "speech_to_speech"]);
    if (defaults.capabilities !== undefined) {
      capabilities(fields, defaults.capabilities, ["defaults", "capabilities"]);
    }
  if (flowDefinition.media_policy !== undefined) media(fields, flowDefinition.media_policy, ["media_policy"], participants);
  for (const [key, value] of Object.entries(participants)) {
    if (!record(value)) continue;
    if (value.capabilities !== undefined) {
      capabilities(fields, value.capabilities, ["participants", key, "capabilities"]);
      if (record(value.capabilities) && Object.hasOwn(value.capabilities, "decisions")) {
        fields.issue(["participants", key, "capabilities", "decisions"], "Change the Decisions model in Call settings → Models.");
      }
      if (value.type === "human" && record(value.capabilities) && Object.hasOwn(value.capabilities, "speech_to_speech")) {
        fields.issue(["participants", key, "capabilities", "speech_to_speech"], "speech-to-speech selections are only supported for AI agents");
      }
    }
    if (value.while_present !== undefined) media(fields, value.while_present, ["participants", key, "while_present"], participants);
  }
  missingModels(fields, flowDefinition, participants);
  if (flowDefinition.wait_sounds !== undefined && flowDefinition.wait_sounds !== null) {
    const sounds = fields.object(flowDefinition.wait_sounds, ["wait_sounds"], ["call_setup", "transfer_to_agent", "transfer_to_human", "transfer_joining"]);
    for (const [slot, value] of Object.entries(sounds)) if (value !== null) audioUrl(fields, value, ["wait_sounds", slot], false);
  }
  visibility(fields, flowDefinition, participants);
  guardrailDecisions(fields, flowDefinition, participants);
}

export function capabilities(fields: Fields, value: unknown, path: string[], allowed: readonly string[] = catalogCapabilities): void {
  const selections = fields.object(value, path, allowed);
  for (const [kind, selection] of Object.entries(selections)) capability(fields, selection, [...path, kind]);
}

function capability(fields: Fields, value: unknown, path: string[]): void {
  const isHumanSTT = path.at(-1) === "speech_to_text";
  const selection = fields.object(value, path, ["provider", "model", "credential_name", "options", "provider_options", ...(path.at(-1) === "model_inference" ? [] : ["languages"]), ...(isHumanSTT ? ["vad"] : [])]);
  const legacyHints = selection.languages;
  if (legacyHints !== undefined && (!Array.isArray(legacyHints) || !legacyHints.every(code => typeof code === "string" && /^[a-z]{2,3}(?:-[a-z0-9]{2,8})*$/i.test(code)) || new Set(legacyHints).size !== legacyHints.length)) {
    fields.issue([...path, "languages"], "must list distinct language tags");
  }
  if (isHumanSTT && Object.hasOwn(selection, "vad") && typeof selection.vad !== "boolean") fields.issue([...path, "vad"], "must be a boolean");
  fields.text(selection.provider, [...path, "provider"], 256);
  fields.text(selection.model, [...path, "model"], 256);
  if (selection.credential_name !== undefined) {
    if (selection.provider === "morse" || selection.provider === "fixture") fields.issue([...path, "credential_name"], "is not supported for a local provider");
    else fields.identifier(selection.credential_name, [...path, "credential_name"]);
  }
  for (const name of ["options", "provider_options"]) if (selection[name] !== undefined) {
    const options = fields.object(selection[name], [...path, name]);
    if (privateData(options)) fields.issue([...path, name], "must contain only public JSON data");
  }
}

function privateData(value: unknown): boolean {
  if (Array.isArray(value)) return value.some(privateData);
  return record(value) && Object.entries(value).some(([key, nested]) => /(?:^|_)(api_key|authorization|password|secret|token)$/i.test(key) || privateData(nested));
}

function media(fields: Fields, value: unknown, path: string[], participants: ObjectValue): void {
  const policy = fields.object(value, path, ["audio_routes", "transcript_routes", "record_audio", "save_transcripts"]);
  for (const permission of ["record_audio", "save_transcripts"]) if (Object.hasOwn(policy, permission) && typeof policy[permission] !== "boolean") fields.issue([...path, permission], "must be a boolean");
  for (const kind of ["audio_routes", "transcript_routes"]) if (policy[kind] !== undefined) {
    for (const [key, targets] of Object.entries(fields.object(policy[kind], [...path, kind]))) {
      const location = [...path, kind, key];
      fields.identifier(key, location);
      if (!Object.hasOwn(participants, key)) fields.issue(location, "must reference a caller, callee or agent");
      if (!Array.isArray(targets)) { fields.issue(location, "must be an array of caller, callee or agent references"); continue; }
      const seen = new Set<string>();
      targets.forEach((target: unknown, index) => {
        const targetPath = [...location, String(index)];
        if (!fields.identifier(target, targetPath)) return;
        if (!Object.hasOwn(participants, target)) fields.issue(targetPath, "must reference a caller, callee or agent");
        if (seen.has(target)) fields.issue(targetPath, "must not be duplicated");
        seen.add(target);
      });
    }
  }
}

export function audioUrl(fields: Fields, value: unknown, path: string[], httpsOnly: boolean): void {
  const reason = httpsOnly ? "must be an HTTPS URL without credentials or a fragment" : "must be an absolute HTTP(S) audio-file URL without user information or fragment, or null";
  try {
    if (typeof value !== "string" || new TextEncoder().encode(value).length > 2048 || !/^https?:\/\//.test(value) || value.includes("#")) throw new Error();
    const url = new URL(value);
    if (!url.hostname || url.username || url.password || (httpsOnly && url.protocol !== "https:") || (url.port && Number(url.port) < 1)) throw new Error();
  } catch { fields.issue(path, reason); }
}

export type EffectiveModelType = "llm" | "speech_to_speech";

export function effectiveModelType(item: ObjectValue, flowDefinition: ObjectValue): EffectiveModelType | undefined {
  const explicit = (item as ObjectValue).model_type;
  if (explicit === "llm" || explicit === "speech_to_speech") return explicit;
  const defaults = record(flowDefinition.defaults) ? (flowDefinition.defaults as ObjectValue) : {};
  const fallback = defaults.model_type;
  if (fallback === "llm" || fallback === "speech_to_speech") return fallback;
  return undefined;
}

function effectiveSelection(item: ObjectValue, flowDefinition: ObjectValue, kind: string): unknown {
  const owned = record(item.capabilities) ? (item.capabilities as ObjectValue)[kind] : undefined;
  if (owned !== undefined) return owned;
  const defaults = record(flowDefinition.defaults) ? (flowDefinition.defaults as ObjectValue) : {};
  const fallback = record(defaults.capabilities) ? (defaults.capabilities as ObjectValue)[kind] : undefined;
  return fallback;
}

function stsTurnControl(selection: unknown): string | undefined {
  if (!record(selection) || !record(selection.options)) return undefined;
  const control = (selection.options as ObjectValue).turn_control;
  return typeof control === "string" ? control : undefined;
}

function needsCallerStt(agent: ObjectValue, flowDefinition: ObjectValue): boolean {
  const mode = effectiveModelType(agent, flowDefinition);
  if (!mode) return false;
  if (mode === "llm") return true;
  const selection = effectiveSelection(agent, flowDefinition, "speech_to_speech");
  if (selection === undefined) return false;
  const control = stsTurnControl(selection);
  return control === "external" || control === "hybrid";
}

function missingModels(fields: Fields, flowDefinition: ObjectValue, participants: ObjectValue): void {
  for (const [key, value] of Object.entries(participants)) {
    if (!record(value) || value.type !== "agent") continue;
    const mode = effectiveModelType(value, flowDefinition);
    if (!mode) continue;
    const kinds = mode === "llm" ? ["model_inference", "text_to_speech"] : ["speech_to_speech"];
    for (const kind of kinds) {
      const selection = effectiveSelection(value, flowDefinition, kind);
      // A defined but malformed selection stays fatal via syntax validation; only absence is a draft.
      if (selection !== undefined) continue;
      const path = ["defaults", "capabilities", kind];
      fields.issues.push({
        code: "missing_model_selection",
        path: [...path],
        reason: `${key} requires ${kind} for agent replies.`,
      });
    }
  }
  missingBriefingVoice(fields, flowDefinition, participants);
  missingCallerStt(fields, flowDefinition, participants);
  missingEntryOpeningVoice(fields, flowDefinition);
}

function missingBriefingVoice(fields: Fields, flowDefinition: ObjectValue, participants: ObjectValue): void {
  const flow = flowDefinition as unknown as FlowDefinition;
  for (const [key, value] of Object.entries(participants)) {
    if (!record(value) || value.type !== "human" || !record(value.connection)) continue;
    if (!needsBriefing(flow, key)) continue;
    if (effectiveSelection(value, flowDefinition, "text_to_speech") !== undefined) continue;
    fields.issues.push({
      code: "missing_model_selection",
      path: ["defaults", "capabilities", "text_to_speech"],
      reason: `${key} needs a briefing voice. Choose Text-to-Speech on this agent or in Call settings → Models.`,
    });
  }
}

function missingCallerStt(fields: Fields, flowDefinition: ObjectValue, participants: ObjectValue): void {
  const defaults = record(flowDefinition.defaults) ? flowDefinition.defaults : {};
  const capabilities = record(defaults.capabilities) ? defaults.capabilities : {};
  if (capabilities.speech_to_text !== undefined) return;
  const required = Object.values(participants).some((agent) =>
    record(agent) && agent.type === "agent" && needsCallerStt(agent, flowDefinition));
  if (!required) return;
  fields.issues.push({
    code: "missing_model_selection",
    path: ["defaults", "capabilities", "speech_to_text"],
    reason: "This flow requires caller speech recognition. Choose a model in Call settings → Models → Speech-to-Text.",
  });
}

function missingEntryOpeningVoice(fields: Fields, flowDefinition: ObjectValue): void {
  const participants = record(flowDefinition.participants) ? (flowDefinition.participants as ObjectValue) : {};
  const entry = participants.__entry__;
  if (!record(entry) || !record(entry.opening)) return;
  const opening = entry.opening as ObjectValue;
  if (opening.type !== "text") return;
  const entryVoice = record(entry.capabilities) ? (entry.capabilities as ObjectValue).text_to_speech : undefined;
  if (entryVoice !== undefined) return;
  const defaults = record(flowDefinition.defaults) ? (flowDefinition.defaults as ObjectValue) : {};
  const capabilities = record(defaults.capabilities) ? (defaults.capabilities as ObjectValue) : {};
  if (capabilities.text_to_speech !== undefined) return;
  fields.issues.push({
    code: "missing_model_selection",
    path: ["participants", "__entry__", "opening"],
    reason: "Choose an Entry voice or set Call settings → Models → Text-to-Speech for the spoken opening.",
  });
}

function guardrailDecisions(fields: Fields, flowDefinition: ObjectValue, participants: ObjectValue): void {
  const owners: string[] = [];
  for (const [key, value] of Object.entries(participants)) {
    if (!record(value) || value.type !== "agent" || !record(value.guardrails)) continue;
    for (const event of ["before_turn", "after_turn", "before_outgoing_transfer"]) {
      const questions = (value.guardrails as ObjectValue)[event];
      if (Array.isArray(questions) && questions.length > 0) {
        owners.push(key);
        break;
      }
    }
  }
  if (!owners.length) return;
  const defaults = record(flowDefinition.defaults) ? flowDefinition.defaults : {};
  const capabilities = record(defaults.capabilities) ? defaults.capabilities as ObjectValue : {};
  // Only absence is a draft per owner. A defined but malformed Decisions value stays
  // fatal via capability syntax validation and must not be represented as absent.
  if (capabilities.decisions !== undefined) return;
  for (const owner of owners) {
    fields.issues.push({
      code: "missing_model_selection",
      path: ["defaults", "capabilities", "decisions"],
      reason: `${owner} requires decisions for guardrails.`,
    });
  }
}

function visibility(fields: Fields, flowDefinition: ObjectValue, participants: ObjectValue): void {
  const levels = ["hidden", "metadata", "full"];
  if (flowDefinition.tool_visibility !== undefined) fields.enumeration(flowDefinition.tool_visibility, ["tool_visibility"], levels);
  if (flowDefinition.tool_visibility_overrides === undefined) return;
  for (const [key, value] of Object.entries(fields.object(flowDefinition.tool_visibility_overrides, ["tool_visibility_overrides"]))) {
    const path = ["tool_visibility_overrides", key];
    const participant = Object.hasOwn(participants, key) ? participants[key] : undefined;
    if (!record(participant) || participant.type !== "agent") { fields.issue(path, "must reference an AI agent"); continue; }
    for (const [tool, level] of Object.entries(fields.object(value, path))) {
      const configured = tool === "transfer" ? Array.isArray(participant.transfers) && participant.transfers.length > 0 : record(participant.tools) && Object.hasOwn(participant.tools, tool);
      if (!configured) fields.issue([...path, tool], "must reference a configured local tool");
      fields.enumeration(level, [...path, tool], levels);
    }
  }
}
