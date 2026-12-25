import type { CatalogCapability, ModelCatalog } from "../modelCatalog";
import { agentModelKinds, type AgentModelMode } from "./agent-models";
import { editSource } from "./editSource";
import { recommendedSelection } from "./seed";
import type { FlowDefinition, SourceDocument } from "./types";

export function defaultAgentModelMode(flowDefinition: FlowDefinition): AgentModelMode {
  return flowDefinition.defaults?.model_type ?? "llm";
}

/** Switch only the call type and best-effort fill a missing selection for the new
 * path. An incomplete catalog never blocks the switch: the missing selection
 * stays a draft issue until the author configures it. Every stored default is
 * preserved, including inactive paths, and participant overrides are never touched. */
export function setDefaultAgentModelMode(document: SourceDocument, mode: AgentModelMode, catalog: ModelCatalog, credentialNames: Record<string, string[]> = {}): SourceDocument {
  return editSource(document, (flowDefinition) => {
    const defaults = (flowDefinition.defaults ??= {});
    defaults.model_type = mode;
    const capabilities = (defaults.capabilities ??= {});
    for (const kind of agentModelKinds[mode]) {
      if (capabilities[kind]) continue;
      try {
        const provider = recommendedProvider(catalog, kind);
        if (!provider) continue;
        capabilities[kind] = recommendedSelection(catalog, kind, provider, credentialNames);
      } catch {
        continue;
      }
    }
  });
}

function recommendedProvider(catalog: ModelCatalog, kind: CatalogCapability): string | undefined {
  return Object.keys(catalog[kind] ?? {}).sort().find((provider) => catalog[kind]![provider]!.some((model) => model.default));
}
