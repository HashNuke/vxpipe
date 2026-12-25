import type { CatalogCapability } from "../modelCatalog";
import { guardrailsSchemaVersion, editSource } from "./editSource";
import type { AgentParticipant, FlowDefinition, CapabilitySelection, FirstMessage, MediaPolicy, Participant, SourceDocument, ToolSelection, WaitSounds } from "./types";

export function participant(flowDefinition: FlowDefinition, key: string): Participant {
  if (!Object.hasOwn(flowDefinition.participants, key)) throw new Error("That agent no longer exists.");
  const value = flowDefinition.participants[key]!;
  if (key === "__entry__" || value.type === "entry") throw new Error("Choose an AI or human agent.");
  return value;
}

export function agent(flowDefinition: FlowDefinition, key: string): AgentParticipant {
  const value = participant(flowDefinition, key);
  if (value.type !== "agent") throw new Error("Choose an AI agent.");
  return value;
}

export function setCapability(document: SourceDocument, key: string | null, kind: CatalogCapability, selection: CapabilitySelection | undefined): SourceDocument {
  return editSource(document, (flowDefinition) => {
    if (key === null && kind === "decisions" && selection) flowDefinition.schema_version = guardrailsSchemaVersion;
    const owner = key === null ? (flowDefinition.defaults ??= {}) : participant(flowDefinition, key);
    const capabilities = owner.capabilities ??= {};
    if (selection === undefined) delete capabilities[kind];
    else capabilities[kind] = structuredClone(selection);
    if (!Object.keys(capabilities).length) delete owner.capabilities;
    if (flowDefinition.defaults && !Object.keys(flowDefinition.defaults).length) delete flowDefinition.defaults;
  });
}

export function setFirstMessage(document: SourceDocument, key: string, value: FirstMessage | undefined): SourceDocument {
  return editSource(document, (flowDefinition) => {
    const target = agent(flowDefinition, key);
    if (value === undefined) delete target.first_message;
    else target.first_message = structuredClone(value);
  });
}

export function setTools(document: SourceDocument, key: string, tools: Record<string, ToolSelection>): SourceDocument {
  return editSource(document, (flowDefinition) => {
    const target = agent(flowDefinition, key);
    const removed = Object.keys(target.tools ?? {}).filter((name) => !Object.hasOwn(tools, name));
    target.tools = structuredClone(tools);
    const visibility = flowDefinition.tool_visibility_overrides;
    if (visibility && Object.hasOwn(visibility, key)) {
      for (const name of removed) delete visibility[key]![name];
    }
  });
}

export function setWaitSounds(document: SourceDocument, value: WaitSounds | undefined): SourceDocument {
  return editSource(document, (flowDefinition) => {
    if (value === undefined) delete flowDefinition.wait_sounds;
    else flowDefinition.wait_sounds = structuredClone(value);
  });
}

export function setMediaPolicy(document: SourceDocument, key: string | null, value: MediaPolicy | undefined): SourceDocument {
  return editSource(document, (flowDefinition) => {
    if (key === null) {
      if (value === undefined) delete flowDefinition.media_policy;
      else flowDefinition.media_policy = structuredClone(value);
    } else {
      const target = participant(flowDefinition, key);
      if (value === undefined) delete target.while_present;
      else target.while_present = structuredClone(value);
    }
  });
}
