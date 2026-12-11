import type { CatalogCapability } from "../modelCatalog";
import { guardrailsSchemaVersion, editSource } from "./editSource";
import type { AgentParticipant, FlowSource, CapabilitySelection, FirstMessage, MediaPolicy, Participant, SourceDocument, ToolSelection, WaitSounds } from "./types";

export function participant(source: FlowSource, key: string): Participant {
  if (!Object.hasOwn(source.participants, key)) throw new Error("That participant no longer exists.");
  const value = source.participants[key]!;
  if (key === "__entry__" || value.type === "entry") throw new Error("Choose an agent or human participant.");
  return value;
}

export function agent(source: FlowSource, key: string): AgentParticipant {
  const value = participant(source, key);
  if (value.type !== "agent") throw new Error("Choose an agent participant.");
  return value;
}

export function setCapability(document: SourceDocument, key: string | null, kind: CatalogCapability, selection: CapabilitySelection | undefined): SourceDocument {
  return editSource(document, (source) => {
    if (key === null && kind === "decisions" && selection) source.schema_version = guardrailsSchemaVersion;
    const owner = key === null ? (source.defaults ??= {}) : participant(source, key);
    const capabilities = owner.capabilities ??= {};
    if (selection === undefined) delete capabilities[kind];
    else capabilities[kind] = structuredClone(selection);
    if (!Object.keys(capabilities).length) delete owner.capabilities;
    if (source.defaults && !Object.keys(source.defaults).length) delete source.defaults;
  });
}

export function setFirstMessage(document: SourceDocument, key: string, value: FirstMessage | undefined): SourceDocument {
  return editSource(document, (source) => {
    const target = agent(source, key);
    if (value === undefined) delete target.first_message;
    else target.first_message = structuredClone(value);
  });
}

export function setTools(document: SourceDocument, key: string, tools: Record<string, ToolSelection>): SourceDocument {
  return editSource(document, (source) => {
    const target = agent(source, key);
    const removed = Object.keys(target.tools ?? {}).filter((name) => !Object.hasOwn(tools, name));
    target.tools = structuredClone(tools);
    const visibility = source.tool_visibility_overrides;
    if (visibility && Object.hasOwn(visibility, key)) {
      for (const name of removed) delete visibility[key]![name];
    }
  });
}

export function setWaitSounds(document: SourceDocument, value: WaitSounds | undefined): SourceDocument {
  return editSource(document, (source) => {
    if (value === undefined) delete source.wait_sounds;
    else source.wait_sounds = structuredClone(value);
  });
}

export function setMediaPolicy(document: SourceDocument, key: string | null, value: MediaPolicy | undefined): SourceDocument {
  return editSource(document, (source) => {
    if (key === null) {
      if (value === undefined) delete source.media_policy;
      else source.media_policy = structuredClone(value);
    } else {
      const target = participant(source, key);
      if (value === undefined) delete target.while_present;
      else target.while_present = structuredClone(value);
    }
  });
}
