import type { CatalogCapability, ModelCatalog } from "../modelCatalog";
import { editSource } from "./editSource";
import { agent } from "./edits";
import { recommendedSelection } from "./seed";
import type { AgentParticipant, CallSpecSource, SourceDocument } from "./types";

export type AgentModelMode = "llm" | "speech_to_speech";
export const agentModelKinds: Record<AgentModelMode, CatalogCapability[]> = {
  llm: ["model_inference", "text_to_speech"],
  speech_to_speech: ["speech_to_speech"],
};

export function selectedAgentModelMode(target: AgentParticipant): AgentModelMode | "inherit" {
  if (target.model_type) return target.model_type;
  const caps = target.capabilities;
  if (caps?.speech_to_speech || caps?.output_speech_to_text) return "speech_to_speech";
  if (caps?.model_inference || caps?.text_to_speech) return "llm";
  return "inherit";
}

export function agentModelMode(source: CallSpecSource, key: string): AgentModelMode {
  const selected = selectedAgentModelMode(agent(source, key));
  if (selected !== "inherit") return selected;
  return source.defaults?.capabilities?.speech_to_speech ? "speech_to_speech" : "llm";
}

export function canSelectAgentModels(source: CallSpecSource, key: string, mode: AgentModelMode, catalog: ModelCatalog): boolean {
  const target = agent(source, key);
  return agentModelKinds[mode].every((kind) => target.capabilities?.[kind] || source.defaults?.capabilities?.[kind]
    || Object.values(catalog[kind] ?? {}).some((models) => models.some((model) => model.default)));
}

export function setAgentModelMode(document: SourceDocument, key: string, mode: AgentModelMode | "inherit", catalog: ModelCatalog, credentialNames: Record<string, string[]> = {}): SourceDocument {
  return editSource(document, (source) => {
    const target = agent(source, key);
    const capabilities = target.capabilities ??= {};
    if (mode === "inherit") {
      delete target.model_type;
      for (const kind of [...agentModelKinds.llm, ...agentModelKinds.speech_to_speech, "output_speech_to_text"] as const) delete capabilities[kind];
      if (!Object.keys(capabilities).length) delete target.capabilities;
      return;
    }
    target.model_type = mode;
    const incompatible = mode === "llm" ? [...agentModelKinds.speech_to_speech, "output_speech_to_text" as const] : agentModelKinds.llm;
    for (const kind of incompatible) delete capabilities[kind];
    delete capabilities.speech_to_text;

    for (const kind of agentModelKinds[mode]) {
      if (capabilities[kind] || source.defaults?.capabilities?.[kind]) continue;
      const provider = Object.keys(catalog[kind] ?? {}).sort().find((provider) => catalog[kind]![provider]!.some((model) => model.default));
      if (!provider) throw new Error("No recommended model is available for this model type. Reload the model catalog.");
      capabilities[kind] = recommendedSelection(catalog, kind, provider, credentialNames);
    }

    if (!Object.keys(capabilities).length) delete target.capabilities;
  });
}
