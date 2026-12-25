import type { CatalogCapability, ModelCatalog, ModelDescriptor } from "../modelCatalog";
import type { Capabilities, CapabilitySelection, SourceDocument } from "./types";
import { requireIdentifier } from "./editSource";

export type NewCallDirection = { direction: "incoming" } | { direction: "outgoing"; service: string };

export function recommendedSelection(catalog: ModelCatalog, capability: CatalogCapability, provider: string, credentialNames: Record<string, string[]> = {}): CapabilitySelection {
  const providers = catalog[capability];
  const models = providers && Object.hasOwn(providers, provider) ? providers[provider] : undefined;
  const model = models?.find((model) => model.default) ?? (capability === "model_inference" ? models?.at(0) : undefined);
  if (!model) throw new Error("No recommended model is available for this provider. Reload the model catalog.");
  return withConfiguredCredential(selectionForModel(provider, model, capability), credentialNames);
}

export function selectionForModel(provider: string, model: ModelDescriptor, capability: CatalogCapability, useDefaultVoice = false): CapabilitySelection {
  const selection: CapabilitySelection = { provider, model: model.id };
  if (model.options) selection.options = structuredClone(model.options);
  if (capability === "text_to_speech" && !useDefaultVoice) {
    if (model.voices && selection.options) delete selection.options[model.voices.parameter];
    return selection;
  }
  if (model.voices) {
    const voice = model.voices.type === "free_text" ? model.voices.default : model.voices.values.find((voice) => voice.default)?.id;
    if (!voice) throw new Error("No recommended voice is available. Reload the model catalog.");
    selection.options = { ...selection.options, [model.voices.parameter]: voice };
  }
  return selection;
}

/** Start a text-capable draft; the author must supply its agent's prompt. */
export function newFlow(catalog: ModelCatalog, choice: NewCallDirection): SourceDocument {
  const providers = Object.keys(catalog.model_inference ?? {}).filter(provider => catalog.model_inference![provider]!.length).sort();
  const provider = providers.includes("google") ? "google" : providers[0];
  if (!provider) throw new Error("No runnable language model is available. Reload the model catalog.");
  if (choice.direction === "outgoing") {
    if (!choice.service || choice.service === "web") throw new Error("Choose a phone service for outgoing calls.");
    requireIdentifier(choice.service);
  }
  const entry = "p1";
  const handler = "p2";
  const capabilities: Capabilities = { model_inference: recommendedSelection(catalog, "model_inference", provider) };
  for (const kind of ["text_to_speech", "speech_to_text"] as const) {
    for (const id of Object.keys(catalog[kind] ?? {}).sort()) {
      const model = catalog[kind]![id]!.find(model => model.default);
      if (model) {
        capabilities[kind] = selectionForModel(id, model, kind, true);
        break;
      }
    }
  }
  return {
    readOnly: false,
    flowDefinition: {
      schema_version: "20261128.01",
      ...(choice.direction === "outgoing" ? { outgoing_call: { callee: entry, handled_by: handler } } : { incoming_call: { caller: entry, handled_by: handler } }),
      defaults: { model_type: "llm", capabilities },
      participant_key_sequence: 2,
      participants: {
        [entry]: { type: "human", name: choice.direction === "outgoing" ? "Callee" : "Caller", connection: choice.direction === "outgoing"
          ? { service: choice.service, mode: "dial", admission: "start_call" }
          : { service: "web", mode: "receive", admission: "start_call" } },
        [handler]: { type: "agent", name: "Agent", prompt: "", ...(choice.direction === "incoming" ? { first_message: { mode: "wait_for_input" as const } } : {}), tools: { hangup: { type: "platform", tool: "hangup" } }, transfers: [] },
      },
    },
  };
}


export function withConfiguredCredential(selection: CapabilitySelection, credentialNames: Record<string, string[]>): CapabilitySelection {
  if (selection.credential_name) return selection;
  const names = credentialNames[selection.provider] ?? [];
  const name = names.includes(selection.provider) ? selection.provider : names.includes("default") ? "default" : names.length === 1 ? names[0] : undefined;
  return name ? { ...selection, credential_name: name } : selection;
}
