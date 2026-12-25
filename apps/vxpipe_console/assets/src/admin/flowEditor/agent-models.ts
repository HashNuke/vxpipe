import type { CatalogCapability } from "../modelCatalog";
import { editSource } from "./editSource";
import { agent } from "./edits";
import type { AgentParticipant, FlowDefinition, SourceDocument } from "./types";

export type AgentModelMode = "llm" | "speech_to_speech";
export const agentModelKinds: Record<AgentModelMode, CatalogCapability[]> = {
  llm: ["model_inference", "text_to_speech"],
  speech_to_speech: ["speech_to_speech"],
};

export function selectedAgentModelMode(target: AgentParticipant): AgentModelMode | "inherit" {
  return target.model_type ?? "inherit";
}

export function agentModelMode(flowDefinition: FlowDefinition, key: string): AgentModelMode {
  const selected = selectedAgentModelMode(agent(flowDefinition, key));
  if (selected !== "inherit") return selected;
  return flowDefinition.defaults?.model_type ?? "llm";
}

export function setAgentModelMode(document: SourceDocument, key: string, mode: AgentModelMode | "inherit"): SourceDocument {
  return editSource(document, (flowDefinition) => {
    const target = agent(flowDefinition, key);
    if (mode === "inherit") {
      delete target.model_type;
      return;
    }
    target.model_type = mode;
  });
}
