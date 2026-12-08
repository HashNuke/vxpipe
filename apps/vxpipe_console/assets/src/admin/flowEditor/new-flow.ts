import { firstProviderModels, type ModelCatalogClient } from "./model-catalog-client";
import { newFlow } from "./seed";

export async function loadIncomingDraft(client: ModelCatalogClient, signal: AbortSignal) {
  const providers = await firstProviderModels(client, "model_inference", models => models.length > 0, signal, "google");
  return newFlow({ model_inference: providers }, { direction: "incoming" });
}
