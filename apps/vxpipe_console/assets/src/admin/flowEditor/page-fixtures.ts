import { modelCatalogFixture } from "../modelCatalogFixtures";
import { editorStoryFixture as editorFixture } from "./editorFixtures";
import type { EditorSnapshot } from "./editor-state";
import { newFlow } from "./seed";

export type EditorScenario = "default" | "new" | "invalid" | "unpublished" | "published" | "outgoing" | "historical" | "long" | "large-integers";
export function pageSnapshot(scenario: EditorScenario): EditorSnapshot {
  if (scenario === "new") return { document: newFlow(modelCatalogFixture, { direction: "incoming" }) };
  const document = structuredClone(editorFixture);
  document.flowDefinition.defaults = {
    model_type: "llm",
    capabilities: {
      model_inference: { provider: "google", model: "gemini-2.5-flash" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    },
  };
  const intake = document.flowDefinition.participants.intake;
  if (scenario === "invalid" && intake?.type === "agent") { intake.prompt = ""; document.flowDefinition.limits = { max_duration_ms: -1 }; }
  if (scenario === "outgoing") {
    delete document.flowDefinition.incoming_call;
    document.flowDefinition.outgoing_call = { callee: "caller", handled_by: "intake", ring_timeout_ms: 30000 };
    document.flowDefinition.participants.caller = { type: "human", connection: { service: "office-phone", mode: "dial", number: "+14155550123" } };
  }
  if (scenario === "long" && intake?.type === "agent") {
    document.flowDefinition.name = "New patient appointment intake, appointment changes, follow-up questions and specialist transfer for the regional care team";
    intake.prompt = "Ask one question at a time. Confirm the appointment date with the caller before booking.\n".repeat(120);
    intake.description = "Handles appointment scheduling and routes complex questions to the appropriate specialist. ".repeat(8);
  }
  if (scenario === "large-integers") {
    document.flowDefinition.call_variables!.sections!.account = { schema: { type: "object", properties: {
      id: { type: "integer", enum: [9007199254740992n, 9007199254740993n], minimum: -9007199254740993n },
    } } };
  }
  if (scenario === "historical") {
    document.readOnly = true;
    document.notice = "Viewing revision 1. This saved revision is read-only.";
    return { document, saved: { flowId: "appointments", revision: 1, publishedRevision: 1 } };
  }
  return { document, saved: { flowId: "appointments", revision: 3, publishedRevision: scenario === "published" ? 3 : scenario === "unpublished" ? 2 : null } };
}
