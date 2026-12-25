import { isAsteriskService, sipId } from "../sipCredentials";
import { briefingIssue } from "./briefing-variables";
import { Fields, record, type ObjectValue } from "./validationFields";
import { editableSchemaVersions } from "./editSource";
import { audioUrl, capabilities, effectiveModelType } from "./validationPolicies";
import { isTransferDestination } from "./participants";
import {
  createPromptByteIndex,
  formatVariableReference,
  hasUnpairedSurrogates,
  isCanonicalVariableReference,
  literalByteRanges,
  parseVariableReference,
} from "./prompt-mentions";

import { participantTypeFields } from "./participant-fields";
import { validateKeypad } from "./validationKeypad";

const common = ["keypad_actions", "type", "description", "capabilities", "while_present"];
const reservedTools = ["transfer", "read_variables", "update_variables", "update_variable"];
const mentionAllowed = ["start", "end", "text", "kind", "syntax", "participant_ref", "section", "field", "tool_ref", "target"];
const variableTools = ["read_variables", "update_variables", "update_variable"];

const textEncoder = new TextEncoder();

export function validateParticipant(fields: Fields, flowDefinition: ObjectValue, key: string, value: unknown, participants: ObjectValue): void {
  const path = ["participants", key];
  if (key === "__entry__" && flowDefinition.schema_version === "20261128.01") {
    const item = fields.object(value, path, ["type", "keypad_actions", "while_present", "wait_for_key_ms", "on_no_key", "opening", "capabilities"]);
    fields.enumeration(item.type, [...path, "type"], ["entry"]);
    validateKeypad(fields, flowDefinition, participants, key, item);
    validateEntrySettings(fields, item, path);
    validateEntryOpening(fields, item, path);
    if (item.capabilities !== undefined) capabilities(fields, item.capabilities, [...path, "capabilities"], ["text_to_speech"]);

    return;
  }
  if (fields.identifier(key, path) && key.startsWith("__") && key.endsWith("__")) {
    fields.issue(path, "keys starting and ending with __ are reserved");
  }
  const item = fields.object(value, path);
  fields.enumeration(item.type, [...path, "type"], ["agent", "human"]);
  const allowed = [...common, ...participantTypeFields(item.type)];
  if (typeof flowDefinition.schema_version === "string" && (editableSchemaVersions as readonly string[]).includes(flowDefinition.schema_version)) allowed.push("name");
  for (const field of Object.keys(item)) if (!allowed.includes(field)) fields.issue([...path, field], "is not supported for this agent type");
  validateKeypad(fields, flowDefinition, participants, key, item);
  fields.text(item.description, [...path, "description"], 1024, true);
  if (item.type === "human") {
    const flowSource = flowDefinition as unknown as Parameters<typeof isTransferDestination>[0];
    if (record(item.connection) && isTransferDestination(flowSource, key)) {
      fields.text(item.transfer_notice, [...path, "transfer_notice"], 4096, true);
      if (typeof item.transfer_notice === "string") {
        const reason = briefingIssue(item.transfer_notice, flowDefinition.call_variables);
        if (reason) fields.issue([...path, "transfer_notice"], reason);
      }
    }
    connection(fields, flowDefinition, key, item.connection, [...path, "connection"]);
  } else if (item.type === "agent") {
    if (typeof item.prompt !== "string" || Array.from(item.prompt.trim()).length < 100) {
      fields.issue([...path, "prompt"], "Write at least 100 characters of instructions for this agent.");
    } else if (hasUnpairedSurrogates(item.prompt)) {
      fields.issue([...path, "prompt"], "must be valid UTF-8 text");
    } else if (textEncoder.encode(item.prompt).length > 32768) {
      fields.issue([...path, "prompt"], "This prompt is too long. Shorten the instructions and try again.");
    }
    if (item.model_type !== undefined) fields.enumeration(item.model_type, [...path, "model_type"], ["llm", "speech_to_speech"]);
    firstMessage(fields, item, path);
    tools(fields, item, path);
    transfers(fields, flowDefinition, item, key, path, participants);
    promptMentions(fields, flowDefinition, key, item, path, participants);
    history(fields, item, path);
    guardrails(fields, flowDefinition, item, path);
  }
}

function validateEntrySettings(fields: Fields, item: ObjectValue, path: string[]) {
  const groups = record(item.keypad_actions) ? item.keypad_actions : {};
  const hasActions = record(groups.caller) && Object.keys(groups.caller).length > 0;
  for (const field of ["wait_for_key_ms", "on_no_key"]) {
    if (!Object.hasOwn(item, field)) continue;
    const location = [...path, field];
    if (!hasActions) fields.issue(location, "requires keypad actions");
    else if (field === "wait_for_key_ms") fields.integer(item[field], location, 1000, 30000);
    else fields.enumeration(item[field], location, ["hangup", "handoff"]);
  }
  if (item.while_present !== undefined) {
    const location = [...path, "while_present"];
    const policy = fields.object(item.while_present, location, ["record_audio"]);
    if (Object.hasOwn(policy, "record_audio") && policy.record_audio !== "inherit" && typeof policy.record_audio !== "boolean") {
      fields.issue([...location, "record_audio"], "must be inherit or a boolean");
    }
  }
}

function validateEntryOpening(fields: Fields, item: ObjectValue, path: string[]): void {
  if (item.opening === undefined || item.opening === null) return;
  const location = [...path, "opening"];
  const opening = fields.object(item.opening, location, ["type", "text", "url"]);
  fields.enumeration(opening.type, [...location, "type"], ["text", "file_url", "none"]);
  if (opening.type !== "text" && Object.hasOwn(opening, "text")) {
    fields.issue([...location, "text"], "is not supported for this opening type");
  }
  if (opening.type !== "file_url" && Object.hasOwn(opening, "url")) {
    fields.issue([...location, "url"], "is not supported for this opening type");
  }
  if (opening.type === "text") fields.text(opening.text, [...location, "text"], 4096);
  if (opening.type === "file_url") audioUrl(fields, opening.url, [...location, "url"], true);
}

function firstMessage(fields: Fields, item: ObjectValue, path: string[]): void {
  if (item.first_message === undefined) return;
  const location = [...path, "first_message"];
  const first = fields.object(item.first_message, location, ["mode", "text"]);
  fields.enumeration(first.mode, [...location, "mode"], ["wait_for_input", "agent_speaks_first", "fixed_text", "generated", "fixed"]);
  if (first.mode === "fixed_text" || first.mode === "fixed") fields.text(first.text, [...location, "text"], 4096);
  else if (Object.hasOwn(first, "text")) fields.issue([...location, "text"], "is only supported in fixed_text mode");
}

function tools(fields: Fields, item: ObjectValue, path: string[]): void {
  if (item.tools === undefined) return;
  for (const [name, value] of Object.entries(fields.object(item.tools, [...path, "tools"]))) {
    const location = [...path, "tools", name];
    fields.identifier(name, location);
    if (reservedTools.includes(name)) fields.issue(location, "collides with a platform tool name");
    const request = name === "data_request" && record(value) && value.type === "platform" && value.tool === "data_request";
    const tool = fields.object(value, location, ["type", "tool", "integration", "conversation_mode", ...(request ? ["settings"] : [])]);
    if (request) {
      const path = [...location, "settings"];
      const settings = fields.object(tool.settings, path, ["url", "success_field", "timeout_seconds", "retry_limit", "retry_mode", "export_approved", "evidence_sections", "protected_tools", "protected_transfers"]);
      fields.text(settings.url, [...path, "url"], 2048);
      const flag = fields.object(settings.success_field, [...path, "success_field"], ["section", "variable"]);
      fields.identifier(flag.section, [...path, "success_field", "section"]);
      fields.text(flag.variable, [...path, "success_field", "variable"], 4096);
      for (const key of ["protected_tools", "protected_transfers", "evidence_sections"]) {
        const list = settings[key];
        if (list !== undefined && (!Array.isArray(list) || list.some(value => typeof value !== "string") || new Set(list).size !== list.length)) fields.issue([...path, key], "must contain unique names");
      }
      if (settings.export_approved !== undefined && settings.export_approved !== true) fields.issue([...path,"export_approved"], "Review the shared sections, then select “Save tool”.");
      if (settings.timeout_seconds !== undefined) fields.integer(settings.timeout_seconds, [...path,"timeout_seconds"], 1, Number.MAX_SAFE_INTEGER);
      if (settings.retry_limit !== undefined) fields.integer(settings.retry_limit, [...path,"retry_limit"], 0, Number.MAX_SAFE_INTEGER);
      if (settings.retry_mode !== undefined) fields.enumeration(settings.retry_mode, [...path,"retry_mode"], ["agent", "automatic"]);
    }
    fields.enumeration(tool.type, [...location, "type"], ["host", "mcp", "platform"]);
    fields.identifier(tool.tool, [...location, "tool"]);
    if (tool.conversation_mode !== undefined) fields.enumeration(tool.conversation_mode, [...location, "conversation_mode"], ["blocking", "non_blocking"]);
    if (tool.type === "mcp") fields.identifier(tool.integration, [...location, "integration"]);
    else if (Object.hasOwn(tool, "integration")) fields.issue([...location, "integration"], "is only supported for MCP tools");
  }
}

function isSpeechAgent(flowDefinition: ObjectValue, item: ObjectValue): boolean {
  return effectiveModelType(item, flowDefinition) === "speech_to_speech";
}

function transfers(
  fields: Fields,
  flowDefinition: ObjectValue,
  item: ObjectValue,
  key: string,
  path: string[],
  participants: ObjectValue,
): void {
  if (item.transfers === undefined) return;
  if (!Array.isArray(item.transfers)) { fields.issue([...path, "transfers"], "must be an array of agent references"); return; }
  const seen = new Set<string>();
  item.transfers.forEach((target: unknown, index) => {
    const location = [...path, "transfers", String(index)];
    if (!fields.identifier(target, location)) return;
    if (seen.has(target)) fields.issue(location, "must not be duplicated");
    seen.add(target);
    if (!Object.hasOwn(participants, target)) { fields.issue(location, "must reference an agent"); return; }
    if (target === key) { fields.issue(location, "must reference another agent"); return; }
    // Allowed + eligible, including rejecting the outgoing callee via entry exclusion.
    try {
      const flowSource = flowDefinition as unknown as Parameters<typeof isTransferDestination>[0];
      if (!isTransferDestination(flowSource, target)) {
        fields.issue(location, "must reference an AI agent or a human agent who can receive transfers");
      }
    } catch {
      const destination = participants[target];
      if (!record(destination) || destination.type !== "agent") {
        fields.issue(location, "must reference an AI agent or a human agent who can receive transfers");
      }
    }
  });
}

function isValidParticipantName(value: unknown): boolean {
  if (typeof value !== "string") return false;
  if (hasUnpairedSurrogates(value)) return false;
  const bytes = textEncoder.encode(value).length;
  if (bytes < 1 || bytes > 128) return false;
  if (value.normalize("NFC") !== value) return false;
  if (value.trim() !== value) return false;
  if (value.startsWith("\uFEFF") || value.endsWith("\uFEFF")) return false;
  if (/[\p{Cc}\p{Zl}\p{Zp}]/u.test(value)) return false;
  return true;
}

function promptMentions(fields: Fields, flowDefinition: ObjectValue, key: string, item: ObjectValue, path: string[], participants: ObjectValue): void {
  if (item.prompt_mentions === undefined) return;
  const location = [...path, "prompt_mentions"];
  if (!Array.isArray(item.prompt_mentions)) { fields.issue(location, "must be a list of prompt mentions"); return; }
  // Historical and unknown schemas reject the field entirely, even when empty.
  if (typeof flowDefinition.schema_version !== "string" || !(editableSchemaVersions as readonly string[]).includes(flowDefinition.schema_version)) {
    fields.issue(location, "is not supported in this schema version");
    return;
  }
  if (typeof item.prompt !== "string") return;
  const prompt = item.prompt as string;
  const index = createPromptByteIndex(prompt);
  const promptBytes = index.bytes;
  const promptSize = index.total;
  const literals = literalByteRanges(prompt);
  let previousEnd = 0;
  let compiledBytes = promptSize;
  item.prompt_mentions.forEach((entry: unknown, indexPos) => {
    const mentionPath = [...location, String(indexPos)];
    const mention = fields.object(entry, mentionPath);
    // Unknown top-level fields, mirroring server normalize_map.
    for (const field of Object.keys(mention)) {
      if (!mentionAllowed.includes(field)) fields.issue([...mentionPath, field], "is not supported");
    }
    const kind = mention.kind;
    fields.enumeration(kind, [...mentionPath, "kind"], ["participant", "variable", "tool"]);
    const start = mention.start;
    const end = mention.end;
    const startIsInt = (typeof start === "number" && Number.isSafeInteger(start) && start >= 0) || (typeof start === "bigint" && start >= 0n);
    const endIsInt = (typeof end === "number" && Number.isSafeInteger(end) && end >= 0) || (typeof end === "bigint" && end >= 0n);
    if (!startIsInt) fields.issue([...mentionPath, "start"], "must be a non-negative integer");
    if (!endIsInt) fields.issue([...mentionPath, "end"], "must be a non-negative integer");
    const startNum = typeof start === "bigint" ? Number(start) : (start as number);
    const endNum = typeof end === "bigint" ? Number(end) : (end as number);
    const shapeOk = startIsInt && endIsInt;
    if (shapeOk) {
      if (!(startNum < endNum)) {
        fields.issue(mentionPath, "must have start less than end");
      } else if (startNum < previousEnd) {
        fields.issue(mentionPath, "must be sorted and non-overlapping");
      }
    }
    if (shapeOk && (startNum < 0 || endNum > promptSize)) {
      fields.issue(mentionPath, "must be within the prompt bytes");
    }
    const inBounds = shapeOk && startNum >= 0 && endNum <= promptSize && startNum < endNum;
    if (inBounds) previousEnd = Math.max(previousEnd, endNum);
    const charStart = shapeOk && inBounds ? index.byteToChar.get(startNum) : undefined;
    const charEnd = shapeOk && inBounds ? index.byteToChar.get(endNum) : undefined;
    if (shapeOk && inBounds && (charStart === undefined || charEnd === undefined)) {
      fields.issue(mentionPath, "must align to character boundaries");
    }
    const boundaryOk = shapeOk && inBounds && charStart !== undefined && charEnd !== undefined;
    const slice = boundaryOk ? prompt.slice(charStart!, charEnd!) : null;
    const text = mention.text;
    if (typeof text !== "string" || text === "") {
      fields.issue([...mentionPath, "text"], "must be a non-empty string");
    } else if (hasUnpairedSurrogates(text)) {
      fields.issue([...mentionPath, "text"], "must be valid UTF-8 text");
    } else if (slice === null || text !== slice) {
      fields.issue([...mentionPath, "text"], "must exactly match the prompt text for its range");
    }
    if (boundaryOk && typeof text === "string" && text === slice) {
      if (isEscapedTriggerBytes(promptBytes, startNum)) {
        fields.issue(mentionPath, "must not bind an escaped trigger");
      } else if ((kind === "participant" || kind === "tool") && isEmailByteContext(promptBytes, startNum)) {
        fields.issue(mentionPath, "must not bind inside an email address");
      } else if (overlapsBytes(literals, startNum, endNum)) {
        fields.issue(mentionPath, "must not bind inside a literal range");
      }
    }
    if (kind === "participant") {
      for (const extra of ["section", "field", "tool_ref", "target"] as const) {
        if (Object.hasOwn(mention, extra)) fields.issue([...mentionPath, extra], "is not supported for this mention kind");
      }
      const syntax = (mention as ObjectValue).syntax;
      if (syntax !== undefined && syntax !== "qualified") {
        fields.issue([...mentionPath, "syntax"], "must be a supported value");
      }
      const qualified = syntax === "qualified";
      if (typeof text === "string") {
        if (!text.startsWith("@")) {
          fields.issue([...mentionPath, "text"], "must start with @");
        } else if (qualified) {
          // Exact token check happens once the ref is known below.
          if (!/^@participant:[A-Za-z0-9_-]{1,128}$/.test(text)) {
            fields.issue([...mentionPath, "text"], "must match its agent reference");
          }
        } else if (!isValidParticipantName(text.slice(1))) {
          fields.issue([...mentionPath, "text"], "must contain valid label text");
        }
      }
      const refPath = [...mentionPath, "participant_ref"];
      const ref = mention.participant_ref;
      if (typeof ref !== "string") {
        fields.issue(refPath, "must be a string");
      } else if (fields.identifier(ref, refPath)) {
        const refStr = ref;
        if (qualified && typeof text === "string" && text !== `@participant:${refStr}`) {
          fields.issue([...mentionPath, "text"], "must match its agent reference");
        }
        const configured = Array.isArray(item.transfers) ? (item.transfers as unknown[]).includes(refStr) : false;
        if (!configured) {
          fields.issue(refPath, "must reference an allowed transfer destination for this agent");
        } else if (!Object.hasOwn(participants, refStr)) {
          fields.issue(refPath, "must reference an agent");
        } else if (refStr === key) {
          fields.issue(refPath, "must reference another agent");
        } else {
          try {
            const flowSource = flowDefinition as unknown as Parameters<typeof isTransferDestination>[0];
            if (!isTransferDestination(flowSource, refStr)) {
              fields.issue(refPath, "must reference an AI agent or a human agent who can receive transfers");
            }
          } catch {
            const destination = participants[refStr];
            if (record(destination) && destination.type === "human") {
              fields.issue(refPath, "must reference an AI agent or a human agent who can receive transfers");
            }
          }
        }
      }
      if (inBounds && typeof text === "string" && typeof (mention as ObjectValue).participant_ref === "string") {
        compiledBytes += textEncoder.encode((mention as ObjectValue).participant_ref as string).length - (endNum - startNum);
      }
    } else if (kind === "variable") {
      for (const extra of ["participant_ref", "syntax", "tool_ref", "target"] as const) {
        if (Object.hasOwn(mention, extra)) fields.issue([...mentionPath, extra], "is not supported for this mention kind");
      }
      const section = mention.section;
      const field = mention.field;
      if (typeof section !== "string") {
        fields.issue([...mentionPath, "section"], "must be a string");
      } else {
        fields.identifier(section, [...mentionPath, "section"]);
      }
      if (typeof field !== "string") {
        fields.issue([...mentionPath, "field"], "must be a string");
      } else if (field === "" || /[\n\r\0]/.test(field) || /[\p{Cc}]/u.test(field) || hasUnpairedSurrogates(field)) {
        fields.issue([...mentionPath, "field"], "must be a non-empty string");
      }
      if (typeof text === "string" && text !== slice) {
        // slice mismatch already reported; skip further text checks to avoid noise
      } else if (typeof text !== "string") {
        // already reported
      } else {
        const parsed = parseVariableReference(text);
        if (!parsed) {
          fields.issue([...mentionPath, "text"], "must be a readable variable reference");
        } else if (
          parsed.section !== section ||
          parsed.field !== field ||
          typeof section !== "string" ||
          typeof field !== "string" ||
          !isCanonicalVariableReference(text, section, field)
        ) {
          fields.issue([...mentionPath, "text"], "must match its section and field");
        }
      }
      const sections = record(flowDefinition.call_variables) && record((flowDefinition.call_variables as ObjectValue).sections)
        ? ((flowDefinition.call_variables as ObjectValue).sections as ObjectValue) : {};
      if (typeof section !== "string" || !Object.hasOwn(sections, section)) {
        fields.issue([...mentionPath, "section"], "must reference a declared Call Variables section");
      } else {
        const sectionValue = sections[section];
        const properties = record(sectionValue) && record((sectionValue as ObjectValue).schema) && record(((sectionValue as ObjectValue).schema as ObjectValue).properties)
          ? ((((sectionValue as ObjectValue).schema as ObjectValue).properties) as ObjectValue) : {};
        if (typeof field !== "string" || !Object.hasOwn(properties, field)) {
          fields.issue([...mentionPath, "field"], "must reference a declared Call Variable");
        }
        const grants = record(item.variable_permissions) ? (item.variable_permissions as ObjectValue) : {};
        const grant = typeof section === "string" && Object.hasOwn(grants, section) ? grants[section] : undefined;
        if (!Array.isArray(grant) || !(grant as unknown[]).includes("read")) {
          fields.issue([...mentionPath, "section"], "must reference a section this agent can read");
        }
      }
      if (inBounds && typeof text === "string" && typeof section === "string" && typeof field === "string") {
        const inner = formatVariableReference(section, field).slice(2, -2);
        compiledBytes += textEncoder.encode(inner).length - (endNum - startNum);
      }
    } else if (kind === "tool") {
      for (const extra of ["participant_ref", "section", "field", "syntax"] as const) {
        if (Object.hasOwn(mention, extra)) fields.issue([...mentionPath, extra], "is not supported for this mention kind");
      }
      const toolRefPath = [...mentionPath, "tool_ref"];
      const toolRef = (mention as ObjectValue).tool_ref;
      if (typeof toolRef !== "string") {
        fields.issue(toolRefPath, "must be a string");
      } else {
        fields.identifier(toolRef, toolRefPath);
      }
      if (typeof text === "string" && typeof toolRef === "string") {
        if (text !== `@tool:${toolRef}`) {
          fields.issue([...mentionPath, "text"], "must match its tool ref");
        }
      } else if (typeof text === "string" && !text.startsWith("@tool:")) {
        fields.issue([...mentionPath, "text"], "must start with @tool:");
      }
      const target = validateToolTarget(fields, (mention as ObjectValue).target, [...mentionPath, "target"]);
      if (target && typeof toolRef === "string" && fields.identifier(toolRef, toolRefPath)) {
        validateToolEligibility(fields, flowDefinition, item, key, participants, toolRef, target, [...mentionPath, "target"]);
      }
      if (inBounds && typeof text === "string" && typeof toolRef === "string") {
        compiledBytes += textEncoder.encode(toolRef).length - (endNum - startNum);
      }
    } else {
      fields.object(entry, mentionPath, ["start", "end", "text", "kind"]);
    }
  });
  if (compiledBytes > 32768) fields.issue([...path, "prompt"], "The resolved prompt is too long. Shorten the instructions and try again.");
}

type ToolTarget =
  | { type: "participant_transfer" }
  | { type: "call_variable"; tool: string }
  | { type: "host"; tool: string }
  | { type: "platform"; tool: string }
  | { type: "mcp"; integration: string; tool: string };

function validateToolTarget(fields: Fields, target: unknown, path: string[]): ToolTarget | undefined {
  const value = fields.object(target, path);
  const type = (value as ObjectValue).type;
  fields.enumeration(type, [...path, "type"], ["participant_transfer", "call_variable", "host", "platform", "mcp"]);
  if (typeof type !== "string") return undefined;
  const allowedByType: Record<string, readonly string[]> = {
    participant_transfer: ["type"],
    call_variable: ["type", "tool"],
    host: ["type", "tool"],
    platform: ["type", "tool"],
    mcp: ["type", "integration", "tool"],
  };
  // Prototype keys like constructor/__proto__/toString must not resolve via
  // inheritance; only own type keys carry field lists.
  const allowed = Object.hasOwn(allowedByType, type) ? allowedByType[type]! : (["type"] as const);
  for (const field of Object.keys(value)) {
    if (!(allowed as readonly string[]).includes(field)) fields.issue([...path, field], "is not supported");
  }
  if (type === "participant_transfer") {
    return { type };
  }
  if (type === "call_variable") {
    const tool = (value as ObjectValue).tool;
    if (typeof tool !== "string") {
      fields.issue([...path, "tool"], "must be a string");
      return undefined;
    }
    fields.enumeration(tool, [...path, "tool"], variableTools);
    return { type, tool };
  }
  if (type === "host" || type === "platform") {
    const tool = (value as ObjectValue).tool;
    if (typeof tool !== "string") {
      fields.issue([...path, "tool"], "must be a string");
      return undefined;
    }
    if (!fields.identifier(tool, [...path, "tool"])) return undefined;
    return { type, tool };
  }
  const integration = (value as ObjectValue).integration;
  const tool = (value as ObjectValue).tool;
  let ok = true;
  if (typeof integration !== "string") {
    fields.issue([...path, "integration"], "must be a string");
    ok = false;
  } else if (!fields.identifier(integration, [...path, "integration"])) ok = false;
  if (typeof tool !== "string") {
    fields.issue([...path, "tool"], "must be a string");
    ok = false;
  } else if (!fields.identifier(tool, [...path, "tool"])) ok = false;
  if (!ok) return undefined;
  return { type: "mcp", integration: integration as string, tool: tool as string };
}

function validateToolEligibility(
  fields: Fields,
  flowDefinition: ObjectValue,
  item: ObjectValue,
  key: string,
  participants: ObjectValue,
  toolRef: string,
  target: ToolTarget,
  path: string[],
): void {
  if (target.type === "participant_transfer") {
    if (toolRef !== "transfer") {
      fields.issue(path, "must reference the transfer tool");
      return;
    }
    const transfers = Array.isArray(item.transfers) ? (item.transfers as unknown[]) : [];
    if (!transfers.length) fields.issue(path, "must reference an enabled tool for this agent");
    return;
  }
  if (target.type === "call_variable") {
    if (toolRef !== target.tool) {
      fields.issue(path, "must reference an enabled tool for this agent");
      return;
    }
    const grants = record(item.variable_permissions) ? (item.variable_permissions as ObjectValue) : {};
    const values = Object.values(grants);
    // Mirror Binding.actions: any grant enables read, only read+write enables updates.
    const hasRead = Object.keys(grants).length > 0;
    const hasWrite = values.some(
      (grant) => Array.isArray(grant) && (grant as unknown[]).includes("read") && (grant as unknown[]).includes("write"),
    );
    const permitted = target.tool === "read_variables" ? hasRead : hasWrite;
    if (!permitted) fields.issue(path, "must reference an enabled tool for this agent");
    return;
  }
  if (target.type === "platform" && target.tool === "idle" && isSpeechAgent(flowDefinition, item)) {
    fields.issue(path, "must reference an enabled tool for this agent");
    return;
  }
  const configured = record(item.tools) ? ((item.tools as ObjectValue)[toolRef] as ObjectValue | undefined) : undefined;
  if (!record(configured)) {
    fields.issue(path, "must reference an enabled tool for this agent");
    return;
  }
  if (target.type === "host" || target.type === "platform") {
    if (configured.type !== target.type || configured.tool !== target.tool) {
      fields.issue(path, "must reference an enabled tool for this agent");
    }
    return;
  }
  if (configured.type !== "mcp" || configured.integration !== target.integration || configured.tool !== target.tool) {
    fields.issue(path, "must reference an enabled tool for this agent");
  }
}

function isTriggerByteStart(promptBytes: Uint8Array, start: number): boolean {
  if (start < 0 || start >= promptBytes.length) return false;
  if (promptBytes[start] === 0x40) return true;
  return promptBytes[start] === 0x7b && start + 1 < promptBytes.length && promptBytes[start + 1] === 0x7b;
}

function isEscapedTriggerBytes(promptBytes: Uint8Array, start: number): boolean {
  if (!isTriggerByteStart(promptBytes, start)) return false;
  let count = 0;
  for (let i = start - 1; i >= 0 && promptBytes[i] === 0x5c; i--) count++;
  return count % 2 === 1;
}

function isEmailByteContext(promptBytes: Uint8Array, start: number): boolean {
  if (start <= 0 || start >= promptBytes.length) return false;
  if (promptBytes[start] !== 0x40) return false;
  const prev = promptBytes[start - 1]!;
  return (prev >= 0x61 && prev <= 0x7a) || (prev >= 0x41 && prev <= 0x5a) || (prev >= 0x30 && prev <= 0x39) || prev === 0x2e || prev === 0x5f || prev === 0x25 || prev === 0x2b || prev === 0x2d;
}

function overlapsBytes(ranges: readonly { start: number; end: number }[], start: number, end: number): boolean {
  // Ranges are sorted disjoint, so binary search for the first range ending after start.
  let lo = 0;
  let hi = ranges.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (ranges[mid]!.end <= start) lo = mid + 1;
    else hi = mid;
  }
  for (let i = lo; i < ranges.length; i++) {
    const range = ranges[i]!;
    if (range.start >= end) break;
    if (start < range.end && end > range.start) return true;
  }
  return false;
}

function history(fields: Fields, item: ObjectValue, path: string[]): void {
  if (item.transfer_history === undefined || item.transfer_history === null) return;
  const location = [...path, "transfer_history"];
  const history = fields.object(item.transfer_history, location, ["mode", "turns"]);
  fields.enumeration(history.mode, [...location, "mode"], ["fresh", "all_spoken", "last_n_spoken", "selected"]);
  if (history.mode === "last_n_spoken") fields.integer(history.turns, [...location, "turns"], 1, Number.MAX_SAFE_INTEGER);
  else if (Object.hasOwn(history, "turns")) fields.issue([...location, "turns"], "is only supported for last_n_spoken mode");
}

function guardrails(fields: Fields, flowDefinition: ObjectValue, item: ObjectValue, path: string[]): void {
  if (item.guardrails === undefined) return;
  const location = [...path, "guardrails"];
  if (flowDefinition.schema_version !== "20261128.01") {
    fields.issue(location, "is not supported in this schema version");
    return;
  }
  const value = fields.object(item.guardrails, location, ["before_turn", "after_turn", "before_outgoing_transfer"]);
  const seen = new Set<string>();
  for (const event of ["before_turn", "after_turn", "before_outgoing_transfer"] as const) {
    if (value[event] === undefined) continue;
    const eventPath = [...location, event];
    if (!Array.isArray(value[event])) { fields.issue(eventPath, "must be a list of questions"); continue; }
    const questions = value[event] as unknown[];
    if (questions.length > 32) fields.issue(eventPath, "must contain at most 32 questions");
    let bytes = 0;
    questions.forEach((entry, index) => {
      const questionPath = [...eventPath, String(index)];
      const question = fields.object(entry, questionPath, ["id", "question", "required_answer", "probability_threshold", "response"]);
      if (question.id !== undefined && (typeof question.id !== "string" || !/^[a-z][a-z0-9_]{0,63}$/.test(question.id))) {
        fields.issue([...questionPath, "id"], "must match [a-z][a-z0-9_]{0,63}");
      } else if (typeof question.id === "string") {
        if (seen.has(question.id)) fields.issue([...questionPath, "id"], "must be unique within the agent");
        seen.add(question.id);
      }
      if (typeof question.question !== "string" || !question.question.trim() || textEncoder.encode(question.question).length > 1024) {
        fields.issue([...questionPath, "question"], "must be a non-empty string of at most 1024 bytes");
      } else {
        bytes += textEncoder.encode(question.question).length;
      }
      if (question.required_answer !== "yes" && question.required_answer !== "no") {
        fields.issue([...questionPath, "required_answer"], question.required_answer === undefined ? "is required" : "must be a supported value");
      }
      if (question.probability_threshold !== undefined) {
        const threshold = question.probability_threshold;
        const valid = typeof threshold === "number" && Number.isFinite(threshold) && threshold >= 0 && threshold <= 1 &&
          /^(0(\.\d{1,2})?|1(\.0{1,2})?)$/.test(String(threshold));
        if (!valid) fields.issue([...questionPath, "probability_threshold"], "must be between 0.00 and 1.00 in hundredth increments");
      }
      if (question.response !== undefined && (typeof question.response !== "string" || textEncoder.encode(question.response).length > 1024)) {
        fields.issue([...questionPath, "response"], "must be a string of at most 1024 bytes");
      }
    });
    if (bytes > 16384) fields.issue(eventPath, "must contain at most 16384 bytes of question text");
    if ((event === "before_turn" || event === "after_turn") && questions.length > 0) {
      if (effectiveModelType(item, flowDefinition) === "speech_to_speech") fields.issue(eventPath, "is not supported for speech-to-speech agents");
    }
  }
}

function connection(fields: Fields, flowDefinition: ObjectValue, key: string, value: unknown, path: string[]): void {
  const item = fields.object(value, path, ["ring_timeout_ms", "service", "mode", "admission", "number", "number_from_variable", "caller_id", "sip_credential_id", "connection_type"]);
  const callee = record(flowDefinition.outgoing_call) && flowDefinition.outgoing_call.callee === key;
  if (Object.hasOwn(item, "ring_timeout_ms")) {
    const ms = item.ring_timeout_ms;
    if (callee || item.mode !== "dial" || item.service === "web" || item.admission === "start_call") fields.issue([...path,"ring_timeout_ms"],"Only staff phones accept a ring time.");
    else if (typeof ms !== "number" || !Number.isInteger(ms / 1000) || ms < 5000 || ms > 60000) fields.issue([...path, "ring_timeout_ms"], "Enter a whole number from 5 to 60 seconds.");
  }
  fields.identifier(item.service, [...path, "service"]);
  fields.enumeration(item.mode, [...path, "mode"], ["receive", "dial"]);
  if (item.mode === "receive") fields.enumeration(item.admission, [...path, "admission"], ["start_call", "transfer"]);
  else if (item.admission !== undefined) fields.enumeration(item.admission, [...path, "admission"], [callee ? "start_call" : "transfer"]);
  if (item.service === "web") {
    if (item.mode === "dial") fields.issue([...path, "mode"], "dial mode requires a configured telephony service");
    for (const name of ["number", "number_from_variable", "sip_credential_id", "connection_type"]) if (Object.hasOwn(item, name)) fields.issue([...path, name], "is not supported for web connections");
    if (Object.hasOwn(item, "caller_id")) fields.issue([...path, "caller_id"], "is not supported for web connections");
    return;
  }
  if (Object.hasOwn(item, "connection_type")) fields.enumeration(item.connection_type, [...path, "connection_type"], ["sip"]);
  if (Object.hasOwn(item, "sip_credential_id") && !sipId(item.sip_credential_id))
    fields.issue([...path, "sip_credential_id"], "Choose a saved SIP login.");
  if (isAsteriskService(item.service)) {
    if (item.connection_type !== "sip" || !sipId(item.sip_credential_id) || item.service !== "asterisk_" + item.sip_credential_id)
      fields.issue([...path, "service"], "Choose a saved Asterisk account.");
    if (callee || item.admission !== (item.mode === "receive" ? "start_call" : "transfer"))
      fields.issue(path, "Choose an incoming SIP account or a transfer destination.");
    for (const field of ["caller_id","number_from_variable",...(item.mode === "receive" ? ["number"] : [])])
      if (Object.hasOwn(item,field)) fields.issue([...path,field],"The PBX manages this field.");
    if (item.mode === "dial" && (typeof item.number !== "string" || !/^[0-9]{1,32}$/.test(item.number)))
      fields.issue([...path,"number"],"Enter a destination extension.");
    return;
  }
  const variable = Object.hasOwn(item, "number_from_variable");
  const number = Object.hasOwn(item, "number");
  if (variable) {
    const location = [...path, "number_from_variable"];
    if (callee) fields.issue(location, "is not supported for an outgoing callee; use number or the request's to");
    else if (item.mode !== "dial") fields.issue(location, "is only supported for dial mode");
    else if (number) fields.issue(location, "must not be combined with number");
    const ref = fields.object(item.number_from_variable, location, ["section", "variable"]);
    fields.identifier(ref.section, [...location, "section"]);
    fields.identifier(ref.variable, [...location, "variable"]);
  }
  if (number || (!callee && !variable)) fields.phone(item.number, [...path, "number"]);
  validateCallerId(fields, flowDefinition, key, item, path);
}

function isEligibleCallerIdTarget(flowDefinition: ObjectValue, key: string, item: ObjectValue): boolean {
  try {
    const flowSource = flowDefinition as unknown as Parameters<typeof isTransferDestination>[0];
    if (!isTransferDestination(flowSource, key)) return false;
  } catch {
    return false;
  }
  return item.service !== "web" && item.mode === "dial";
}

function incomingCallerIdAvailable(flowDefinition: ObjectValue, service: unknown): boolean {
  if (typeof service !== "string" || !service) return false;
  const incoming = record(flowDefinition.incoming_call) ? (flowDefinition.incoming_call as ObjectValue) : undefined;
  const callerKey = incoming?.caller;
  if (typeof callerKey !== "string" || !callerKey) return false;
  const participants = record(flowDefinition.participants) ? (flowDefinition.participants as ObjectValue) : {};
  const caller = record(participants[callerKey]) ? (participants[callerKey] as ObjectValue) : undefined;
  if (!caller || caller.type !== "human" || !record(caller.connection)) return false;
  const connection = caller.connection as ObjectValue;
  if (connection.service !== service) return false;
  if (connection.service === "web" || connection.mode !== "receive") return false;
  if (connection.admission !== "start_call" && connection.admission !== undefined) return false;
  return typeof connection.number === "string" && /^\+[1-9][0-9]{1,14}$/.test(connection.number);
}

function validateCallerId(
  fields: Fields,
  flowDefinition: ObjectValue,
  key: string,
  item: ObjectValue,
  path: string[],
): void {
  const location = [...path, "caller_id"];
  const hasCallerId = Object.hasOwn(item, "caller_id");
  const eligible = isEligibleCallerIdTarget(flowDefinition, key, item);
  if (!eligible) {
    if (hasCallerId) fields.issue(location, "is only supported for transfer staff phone connections");
    return;
  }
  if (!hasCallerId) {
    fields.issues.push({
      code: "caller_id_required",
      path: location,
      reason: "Choose a caller ID (Call from) for this transfer.",
    });
    return;
  }
  const value = item.caller_id;
  if (!record(value)) {
    fields.issue(location, "must have type incoming_number or type number with a number string");
    return;
  }
  const type = (value as ObjectValue).type;
  const keys = Object.keys(value as ObjectValue);
  if (type === "incoming_number") {
    if (keys.length !== 1) {
      fields.issue(location, "must have type incoming_number or type number with a number string");
      return;
    }
    if (!incomingCallerIdAvailable(flowDefinition, item.service)) {
      fields.issues.push({
        code: "caller_id_incoming_unavailable",
        path: location,
        reason: "Same as incoming number needs a fixed phone incoming connection on the same service.",
      });
    }
    return;
  }
  if (type === "number") {
    if (keys.length !== 2 || typeof (value as ObjectValue).number !== "string") {
      fields.issue(location, "must have type incoming_number or type number with a number string");
      return;
    }
    const number = (value as ObjectValue).number as string;
    if (!/^\+[1-9][0-9]{1,14}$/.test(number)) {
      fields.issues.push({
        code: "caller_id_invalid",
        path: location,
        reason: "Caller ID must be a valid E.164 number, for example +15550001000.",
      });
    }
    return;
  }
  fields.issue(location, "must have type incoming_number or type number with a number string");
}
