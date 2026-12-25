import type { SourceDocument } from "./types";

export const editorFixture: SourceDocument = {
  readOnly: false,
  flowDefinition: {
    schema_version: "20261128.01",
    name: "New Patient Appointment Intake",
    incoming_call: { caller: "caller", handled_by: "intake" },
    defaults: {
      model_type: "llm",
      capabilities: {
        model_inference: { provider: "fixture", model: "test" },
        text_to_speech: { provider: "morse", model: "morse" },
        speech_to_text: { provider: "morse", model: "morse" },
      },
    },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      intake: { type: "agent", prompt: "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed.", transfers: ["specialist"], tools: { availability: { type: "host", tool: "availability" } }, variable_permissions: { appointment: ["read", "write"] } },
      specialist: { type: "human", description: "Appointment specialist", connection: { service: "web", mode: "receive", admission: "transfer" }, transfer_notice: "Please help this caller with their appointment." },
    },
    call_variables: { sections: { appointment: { schema: { type: "object", properties: { date: { type: "string" } } } } } },
  },
};

/** Storybook uses installed built-ins; host test doubles stay in unit-test fixtures. */
export const editorStoryFixture = structuredClone(editorFixture);
if (editorStoryFixture.flowDefinition.defaults?.capabilities) {
  editorStoryFixture.flowDefinition.defaults.capabilities.model_inference = { provider: "google", model: "gemini-2.5-flash" };
}
if (editorStoryFixture.flowDefinition.participants.intake?.type === "agent") {
  editorStoryFixture.flowDefinition.participants.intake.tools = { get_current_time: { type: "platform", tool: "get_current_time" } };
}
