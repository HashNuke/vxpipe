import { copyEditableSource } from "./saved-question-ids";
import type { FlowDefinition, SourceDocument } from "./types";

export const guardrailsSchemaVersion = "20261128.01";
export const editableSchemaVersions = [guardrailsSchemaVersion];

export function editSource(document: SourceDocument, change: (flowDefinition: FlowDefinition) => void): SourceDocument {
  if (document.readOnly || !editableSchemaVersions.includes(document.flowDefinition.schema_version)) {
    throw new Error("This historical flow is read-only.");
  }
  const flowDefinition = copyEditableSource(document.flowDefinition);
  change(flowDefinition);
  return { ...document, flowDefinition };
}

export function requireIdentifier(key: string): void {
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(key)) {
    throw new Error("Use 1–128 letters, numbers, underscores or hyphens for the key.");
  }
}
