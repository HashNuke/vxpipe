import { editorStoryFixture } from "./editorFixtures";
import type { SourceDocument } from "./types";

export function libraryPhones(fallback: string, includeAgent = true): SourceDocument {
  const document = structuredClone(editorStoryFixture);
  document.flowDefinition.name = "Library";
  document.flowDefinition.participants = {
    caller: { type: "human", name: "Library", connection: { service: "telnyx", mode: "receive", admission: "start_call", number: "+15550001000" } },
    desk: { type: "human", name: "Librarian", connection: { service: "telnyx", mode: "dial", number: "+15550001234", ring_timeout_ms: 20000, caller_id: {type:"incoming_number"} } },
    second: { type: "human", name: "Backup librarian", connection: { service: "telnyx", mode: "dial", number: "+15550001235", ring_timeout_ms: 15000, caller_id: {type:"incoming_number"} } },
    reception: { type: "agent", name: "AI receptionist", prompt: "Help the caller with a library request." },
  };
  if (!includeAgent) delete document.flowDefinition.participants.reception;
  document.flowDefinition.incoming_call = { caller: "caller", handled_by: "desk", phone_handler: { fallback } };
  return document;
}
