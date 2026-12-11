import { effectiveParticipantName } from "./participant-names";
import type { AgentParticipant, FlowSource, SourceDocument, VariableSchema } from "./types";

export const keypadKeys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "*", "#"] as const;
export type KeypadKey = typeof keypadKeys[number];
export type KeypadTarget = { type: "variable"; section: string; path: string[] } | { type: "transfer"; participant: string };
/** The reserved caller role or a participant key from this flow. */
export type Presser = string;
export type KeypadAction = KeypadTarget & { key: KeypadKey; pressed_by: Presser };
export type KeypadActions = KeypadAction[];

export function keyAvailable(actions: KeypadActions, presser: Presser, key: KeypadKey, editing?: KeypadAction) {
  return (editing?.pressed_by === presser && editing.key === key) ||
    !actions.some(action => action.pressed_by === presser && action.key === key);
}

export function presserLabel(source: FlowSource, owner: string, presser: Presser) {
  if (presser === "caller") return "Caller";
  return presser === owner ? "Agent" : effectiveParticipantName(source, presser);
}

export function missingPresser(source: FlowSource, presser: Presser) {
  return presser !== "caller" && !Object.hasOwn(source.participants, presser);
}

export function selectablePressers(document: SourceDocument, owner: string) {
  return document.source.participants[owner]?.type === "human" && owner !== "caller" ? ["caller", owner] : ["caller"];
}

export type TargetOption = { action: KeypadTarget; label: string; kind: "variable" | "human" | "agent" };

function hasType(schema: VariableSchema, type: "object" | "boolean") {
  return schema.type === type || (Array.isArray(schema.type) && schema.type.length === 2 &&
    schema.type.includes(type) && schema.type.includes("null"));
}

function canWrite(agent: AgentParticipant, section: string) {
  const grants = agent.variable_permissions;
  return grants && Object.hasOwn(grants, section) && grants[section]?.some(permission => permission === "write");
}

export function transferTargetIssue({ source }: SourceDocument, participantKey: string, destination: string) {
  if (!Object.hasOwn(source.participants, destination)) return "Missing participant.";
  const owner = source.participants[participantKey];
  if (owner?.type === "human") {
    return source.participants[destination]?.type === "agent" ? undefined : "Destination must be an agent.";
  }
  return owner?.transfers?.includes(destination) ? undefined : "Destination removed from Transfers.";
}

export function variableTargetIssue({ source }: SourceDocument, participantKey: string, action: Extract<KeypadTarget, { type: "variable" }>) {
  const sections = source.call_variables?.sections;
  if (!sections || !Object.hasOwn(sections, action.section)) return "Variable section no longer exists.";
  const agent = source.participants[participantKey];
  if (agent?.type !== "agent" || !canWrite(agent, action.section)) return "Write access to this section is required.";
  let schema = sections[action.section]!.schema;
  for (const segment of action.path) {
    if (!hasType(schema, "object") || !schema.properties || !Object.hasOwn(schema.properties, segment)) return "Variable no longer exists.";
    schema = schema.properties[segment]!;
  }
  return hasType(schema, "boolean") ? undefined : "Variable is no longer a boolean variable.";
}

function booleanPaths(schema: VariableSchema, path: string[]): string[][] {
  if (hasType(schema, "boolean")) return [path];
  if (!hasType(schema, "object")) return [];
  return Object.entries(schema.properties ?? {}).flatMap(([name, child]) => booleanPaths(child, [...path, name]));
}

export function targetId(action: KeypadTarget) {
  return JSON.stringify(action.type === "variable" ? [action.section, ...action.path] : action.participant);
}

export function keypadOptions({ source }: SourceDocument, participantKey: string) {
  const agent = source.participants[participantKey];
  const variables: TargetOption[] = [];
  const transfers: TargetOption[] = [];
  if (agent?.type === "agent") {
    for (const [section, { schema }] of Object.entries(source.call_variables?.sections ?? {})) {
      if (!canWrite(agent, section)) continue;
      for (const path of booleanPaths(schema, []).filter(path => path.length)) {
        variables.push({ action: { type: "variable", section, path }, label: [section, ...path].join("."), kind: "variable" });
      }
    }
  }
  const destinations = agent?.type === "human"
    ? Object.keys(source.participants).filter(key => key !== participantKey && source.participants[key]?.type === "agent")
    : agent?.transfers;
  for (const participant of new Set(destinations)) {
    if (!Object.hasOwn(source.participants, participant)) continue;
    transfers.push({ action: { type: "transfer", participant }, label: effectiveParticipantName(source, participant),
      kind: source.participants[participant]!.type });
  }
  const byLabel = (a: TargetOption, b: TargetOption) => a.label.localeCompare(b.label);
  return { variables: variables.sort(byLabel), transfers: transfers.sort(byLabel) };
}

