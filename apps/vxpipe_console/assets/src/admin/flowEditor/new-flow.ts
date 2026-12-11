import { findProviderModels, type ModelCatalogClient } from "./model-catalog-client";
import { newFlow } from "./seed";

export async function loadIncomingDraft(client: ModelCatalogClient, signal: AbortSignal) {
  const [model_inference, text_to_speech, speech_to_text] = await Promise.all([
    findProviderModels(client, "model_inference", models => models.length > 0, signal, "google"),
    findProviderModels(client, "text_to_speech", models => models.some(model => model.default), signal),
    findProviderModels(client, "speech_to_text", models => models.some(model => model.default), signal),
  ]);
  return newFlow({ model_inference, text_to_speech, speech_to_text }, { direction: "incoming" });
}
