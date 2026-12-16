import { stringifySourceJson } from "./source-json";
import { copyEditableSource } from "./saved-question-ids";
import type { FlowSource, SourceDocument } from "./types";

export const guardrailsSchemaVersion = "20261128.01";
export const editableSchemaVersions = [guardrailsSchemaVersion];

export function editSource(document: SourceDocument, change: (source: FlowSource) => void): SourceDocument {
  if (document.readOnly || !editableSchemaVersions.includes(document.source.schema_version)) {
    throw new Error("This historical flow is read-only.");
  }
  const source = copyEditableSource(document.source);
  change(source);
  invalidateApproval(document, source);
  return { ...document, source };
}

export function invalidateApproval(document: SourceDocument, source: FlowSource, jsonEdit = false) {
  for (const [key, participant] of Object.entries(source.participants)) {
    if (participant?.type !== "agent") continue;
    const settings = participant.tools?.data_request?.settings;
    const previous = document.source.participants[key];
    const prior = previous?.type === "agent" ? previous.tools?.data_request?.settings : undefined;
    if (settings?.export_approved && ((jsonEdit && (!prior?.export_approved || prior.url !== settings.url)) ||
        (prior?.export_approved && exportScope(document.source, key) !== exportScope(source, key)))) {
      settings.export_approved = false;
    }
  }
}

export function requireIdentifier(key: string): void {
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(key)) {
    throw new Error("Use 1–128 letters, numbers, underscores or hyphens for the key.");
  }
}

function exportScope(source: FlowSource, key: string) {
  const agent = source.participants[key];
  if (agent?.type !== "agent") return;
  return stringifySourceJson(Object.keys(agent.variable_permissions ?? {}).sort().map(section =>
    [section, source.call_variables?.sections?.[section]?.schema]));
}
