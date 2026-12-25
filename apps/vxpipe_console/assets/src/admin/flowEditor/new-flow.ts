import { selectedConnection } from "./connection-selection";
import type { EditorLookups } from "./inspectorTypes";
import { findProviderModels, type ModelCatalogClient } from "./model-catalog-client";
import { newFlow } from "./seed";
import type { Connection, SourceDocument } from "./types";
import { currentSchemaVersion } from "./validation";

type Phones = Pick<EditorLookups, "asteriskAccounts" | "telephonyServices">;

export async function loadIncomingDraft(client: ModelCatalogClient, signal: AbortSignal, phones?: Phones) {
  const model_inference = await findProviderModels(client, "model_inference", models => models.length > 0, signal, "google");
  if (!Object.keys(model_inference).length && phones) {
    const draft = staffDraft(phones);
    if (draft) return draft;
  }
  const [text_to_speech, speech_to_text] = await Promise.all([
    findProviderModels(client, "text_to_speech", models => models.some(model => model.default), signal),
    findProviderModels(client, "speech_to_text", models => models.some(model => model.default), signal),
  ]);
  return newFlow({ model_inference, text_to_speech, speech_to_text }, { direction: "incoming" });
}

function staffDraft(phones: Phones): SourceDocument | undefined {
  const account = phones.asteriskAccounts?.[0];
  const service = account?.service ?? phones.telephonyServices.find(item => item.provider === "telnyx" || item.provider === "twilio")?.key;
  if (!service) return;
  // Leave the destination blank. Selecting an incoming number or assigning
  // a PBX account to this flow is always a separate author action.
  const caller: Connection = { service: "web", mode: "receive", admission: "start_call" };
  const desk = selectedConnection("transfer", caller, { service, loginId: account?.id });
  return {
    readOnly: false,
    flowDefinition: {
      schema_version: currentSchemaVersion,
      incoming_call: { caller: "p1", handled_by: "p2", phone_handler: {} },
      defaults: { model_type: "llm", capabilities: {} },
      participant_key_sequence: 2,
      participants: {
        p1: { type: "human", name: "Caller", connection: caller },
        p2: { type: "human", name: "Staff", connection: desk },
      },
    },
  };
}
