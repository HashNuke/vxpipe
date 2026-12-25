import { isTransferDestination } from "./transfer-destination";
import { record, type ObjectValue } from "./validationFields";
import { keypadPressers, transferAllowlist } from "./participant-fields";
import { effectiveParticipantName } from "./participant-names";
import type { SourceDocument, VariableSchema } from "./types";

export const keypadKeys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "*", "#"] as const;
export type KeypadKey = typeof keypadKeys[number];
export type KeypadTarget = { type: "variable"; section: string; path: string[] } | { type: "transfer"; participant: string };
export type Presser = "caller" | "self";
export type KeypadAction = KeypadTarget & { key: KeypadKey; pressed_by: Presser };
export type KeypadActions = Partial<Record<Presser, Partial<Record<KeypadKey, KeypadTarget>>>>;

type Position = { key: string; pressed_by: string };

export function keypadRows(groups: unknown) {
  if (!record(groups)) return [];
  const rows = Object.entries(groups).flatMap(([pressed_by, group]) =>
    record(group) ? Object.entries(group).map(([key, value]) => ({ pressed_by, key, value })) : []);
  const rank = (key: string) => {
    const index = keypadKeys.indexOf(key as KeypadKey);
    return index < 0 ? keypadKeys.length : index;
  };
  return rows.sort((a, b) => rank(a.key) - rank(b.key) || a.key.localeCompare(b.key)
    || a.pressed_by.localeCompare(b.pressed_by));
}

function samePosition(a: Position, b: Position) {
  return a.key === b.key && a.pressed_by === b.pressed_by;
}

export function keyAvailable(rows: Position[], presser: Presser, key: KeypadKey, editing?: Position) {
  return !rows.some(row => row.pressed_by === presser && row.key === key && !(editing && samePosition(row, editing)));
}

export function presserLabel(presser: Presser) {
  return presser === "caller" ? "Caller" : "Agent";
}

export function selectablePressers(document: SourceDocument, owner: string): Presser[] {
  const participant = document.flowDefinition.participants[owner];
  return keypadPressers(participant?.type).filter(presser => {
    const group = participant?.keypad_actions?.[presser];
    return group === undefined || record(group);
  });
}

export type TargetOption = { action: KeypadTarget; label: string; kind: "variable" | "human" | "agent" };

function hasType(schema: unknown, type: "object" | "boolean"): boolean {
  return record(schema) && (schema.type === type || (Array.isArray(schema.type) && schema.type.length === 2 &&
    schema.type.includes(type) && schema.type.includes("null")));
}

function canWrite(agent: ObjectValue, section: string) {
  const grants = agent.variable_permissions;
  const grant = record(grants) && Object.hasOwn(grants, section) ? grants[section] : undefined;
  return Array.isArray(grant) && grant.includes("write");
}

export function transferIssue(participants: ObjectValue, ownerKey: string, key: string, allowlist: readonly unknown[] | undefined) {
  const destination = Object.hasOwn(participants, key) ? participants[key] : undefined;
  if (!record(destination) || key === "__entry__") return "Missing agent.";
  if (ownerKey === "__entry__") return undefined;
  if (allowlist !== undefined) return allowlist.includes(key) ? undefined : "Destination removed from Transfers.";
  return key !== ownerKey && destination.type === "agent" ? undefined : "Destination must be an agent.";
}

export function transferTargetIssue({ flowDefinition }: SourceDocument, participantKey: string, destination: string) {
  const owner = flowDefinition.participants[participantKey];
  return transferIssue(flowDefinition.participants, participantKey, destination, owner ? transferAllowlist(owner) : []);
}

export function variableIssue(variables: unknown, owner: ObjectValue, section: string, path: unknown) {
  const sections = record(variables) ? variables.sections : undefined;
  const definition = record(sections) && Object.hasOwn(sections, section) ? sections[section] : undefined;
  if (!record(definition)) return { field: "section", reason: "Variable section no longer exists." };
  if (owner.type !== "agent" || !canWrite(owner, section)) return { field: "section", reason: "Write access to this section is required." };
  if (!Array.isArray(path) || !path.length) return { field: "path", reason: "Select a boolean variable." };
  let schema = definition.schema;
  for (const segment of path) {
    if (!record(schema) || !hasType(schema, "object") || !record(schema.properties) || typeof segment !== "string" || !Object.hasOwn(schema.properties, segment)) {
      return { field: "path", reason: "Variable no longer exists." };
    }
    schema = schema.properties[segment];
  }
  if (!hasType(schema, "boolean")) return { field: "path", reason: "Variable is no longer a boolean variable." };
}

export function variableTargetIssue({ flowDefinition }: SourceDocument, participantKey: string, action: Extract<KeypadTarget, { type: "variable" }>) {
  return variableIssue(flowDefinition.call_variables, flowDefinition.participants[participantKey] ?? {}, action.section, action.path)?.reason;
}

export function booleanPaths(schema: VariableSchema, path: string[]): string[][] {
  if (hasType(schema, "boolean")) return [path];
  if (!hasType(schema, "object")) return [];
  return Object.entries(schema.properties ?? {}).flatMap(([name, child]) => booleanPaths(child, [...path, name]));
}

export function targetId(action: KeypadTarget) {
  return JSON.stringify(action.type === "variable" ? [action.section, ...action.path] : action.participant);
}

export function keypadOptions({ flowDefinition }: SourceDocument, participantKey: string) {
  const owner = flowDefinition.participants[participantKey];
  const variables: TargetOption[] = [];
  const transfers: TargetOption[] = [];
  if (owner?.type === "agent") {
    for (const [section, { schema }] of Object.entries(flowDefinition.call_variables?.sections ?? {})) {
      if (!canWrite(owner, section)) continue;
      for (const path of booleanPaths(schema, []).filter(path => path.length)) {
        variables.push({ action: { type: "variable", section, path }, label: [section, ...path].join("."), kind: "variable" });
      }
    }
  }
  const allowlist = owner ? transferAllowlist(owner) : [];
  for (const participant of Object.keys(flowDefinition.participants)) {
    const kind = flowDefinition.participants[participant]!.type;
    if (kind === "entry" || transferIssue(flowDefinition.participants, participantKey, participant, allowlist)) continue;
    if (participantKey === "__entry__" && !isTransferDestination(flowDefinition, participant)) continue;
    transfers.push({ action: { type: "transfer", participant }, label: effectiveParticipantName(flowDefinition, participant),
      kind });
  }
  const byLabel = (a: TargetOption, b: TargetOption) => a.label.localeCompare(b.label);
  return { variables: variables.sort(byLabel), transfers: transfers.sort(byLabel) };
}

