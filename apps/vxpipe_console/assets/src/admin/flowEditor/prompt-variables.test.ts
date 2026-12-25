import { expect, test } from "vitest";
import { parseSource } from "./source";
import { renameSection, renameVariableField, removeVariableField } from "./variables";
import { validateSource } from "./validation";

function documentWithBinding() {
  const prompt = "Check {{case.status}} today with extra instructions to reach one hundred characters for the agent prompt validation rule.";
  const start = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("{{case.status}}"))).length;
  return parseSource(JSON.stringify({ schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    incoming_call: { caller: "caller", handled_by: "assistant" },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      assistant: { type: "agent", prompt, variable_permissions: { case: ["read"] },
        prompt_mentions: [{ start, end: start + new TextEncoder().encode("{{case.status}}").length, text: "{{case.status}}", kind: "variable", section: "case", field: "status" }] },
    },
    call_variables: { sections: { case: { schema: { type: "object", properties: { status: { type: "string" } } } } } } }));
}

test("renaming a section updates bound prompts and byte ranges", () => {
  const renamed = renameSection(documentWithBinding(), "case", "ticket");
  const assistant = renamed.flowDefinition.participants.assistant!;
  if (assistant.type !== "agent") throw new Error("expected agent");
  expect(assistant.prompt).toContain("{{ticket.status}}");
  expect(assistant.prompt_mentions).toEqual([expect.objectContaining({ section: "ticket", field: "status", text: "{{ticket.status}}" })]);
  const mention = assistant.prompt_mentions![0]!;
  expect(assistant.prompt.slice(Number(0))).toContain("{{ticket.status}}");
  expect(new TextEncoder().encode(assistant.prompt.slice(0, assistant.prompt.indexOf("{{ticket.status}}"))).length).toBe(mention.start);
  expect(validateSource(renamed.flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);
});

test("renaming a field updates bound prompts including bracket notation", () => {
  const renamed = renameVariableField(documentWithBinding(), "case", "status", "external.id");
  const assistant = renamed.flowDefinition.participants.assistant!;
  if (assistant.type !== "agent") throw new Error("expected agent");
  expect(assistant.prompt).toContain('{{case["external.id"]}}');
  expect(assistant.prompt_mentions![0]).toMatchObject({ section: "case", field: "external.id", text: '{{case["external.id"]}}' });
  expect(validateSource(renamed.flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);
});

test("deleting a field leaves a repairable prompt error", () => {
  const removed = removeVariableField(documentWithBinding(), "case", "status");
  const assistant = removed.flowDefinition.participants.assistant!;
  if (assistant.type !== "agent") throw new Error("expected agent");
  expect(assistant.prompt_mentions).toHaveLength(1);
  expect(validateSource(removed.flowDefinition).map((issue) => issue.path)).toContainEqual(["participants", "assistant", "prompt_mentions", "0", "field"]);
});

test("renaming a section preserves unrelated stale prompt text and metadata", () => {
  const document = documentWithBinding();
  document.flowDefinition.participants.other = { type: "agent", prompt: "Pay @Bob.",
    prompt_mentions: [{ kind: "participant", participant_ref: "p5", start: 4, end: 8, text: "@Old" }] };
  expect(renameSection(document, "case", "ticket").flowDefinition.participants.other).toEqual(document.flowDefinition.participants.other);
});

test("a rename cannot overwrite a stale authored occurrence", () => {
  const document = documentWithBinding();
  const agent = document.flowDefinition.participants.assistant!;
  if (agent.type !== "agent") throw new Error("expected agent");
  agent.prompt = agent.prompt.replace("status", "reason");
  expect(() => renameSection(document, "case", "ticket")).toThrow(/prompt/i);
  expect(agent.prompt).toContain("{{case.reason}}");
});

test("renaming a variable preserves another participant's explicitly empty bindings", () => {
  const document = documentWithBinding();
  document.flowDefinition.participants.other = { type: "agent", prompt: "Help.", prompt_mentions: [] };
  expect(renameSection(document, "case", "ticket").flowDefinition.participants.other).toEqual(document.flowDefinition.participants.other);
  expect(renameVariableField(document, "case", "status", "code").flowDefinition.participants.other).toEqual(document.flowDefinition.participants.other);
});
