import { expect, test } from "vitest";
import { parseSource } from "./source";
import { validateSource } from "./validation";

function sourceWithMentions() {
  return parseSource(JSON.stringify({ schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    incoming_call: { caller: "caller", handled_by: "intake" },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      intake: { type: "agent", prompt: "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed. Transfer to @Specialist.", transfers: ["specialist"] },
      specialist: { type: "human", connection: { service: "web", mode: "receive", admission: "transfer" } },
    },
    call_variables: { sections: { case: { schema: { type: "object", properties: { status: { type: "string" } } } } } } }));
}

test("valid participant and variable mentions pass validation", () => {
  const document = sourceWithMentions();
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  const prompt = "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed. Transfer to @specialist and check {{case.status}} for context. Keep helping the caller with clear follow-up questions.";
  const specialistStart = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@specialist"))).length;
  const specialistText = "@specialist";
  const variableStart = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("{{case.status}}"))).length;
  intake.prompt = prompt;
  intake.variable_permissions = { case: ["read"] };
  intake.prompt_mentions = [
    { start: specialistStart, end: specialistStart + new TextEncoder().encode(specialistText).length, text: specialistText, kind: "participant", participant_ref: "specialist" },
    { start: variableStart, end: variableStart + new TextEncoder().encode("{{case.status}}").length, text: "{{case.status}}", kind: "variable", section: "case", field: "status" },
  ];
  expect(validateSource(document.flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);
});

test("dangling participant and unknown variable mentions are repairable errors", () => {
  const document = sourceWithMentions();
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  const prompt = "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed. See @ghost and {{case.missing}} today with extra words to pass length.";
  const ghostStart = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@ghost"))).length;
  const missingStart = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("{{case.missing}}"))).length;
  intake.prompt = prompt;
  intake.prompt_mentions = [
    { start: ghostStart, end: ghostStart + "@ghost".length, text: "@ghost", kind: "participant", participant_ref: "ghost" },
    { start: missingStart, end: missingStart + "{{case.missing}}".length, text: "{{case.missing}}", kind: "variable", section: "case", field: "missing" },
  ];
  const paths = validateSource(document.flowDefinition).map((issue) => issue.path);
  expect(paths).toContainEqual(["participants", "intake", "prompt_mentions", "0", "participant_ref"]);
  expect(paths).toContainEqual(["participants", "intake", "prompt_mentions", "1", "field"]);
});

test("overlapping ranges and stale text fail validation", () => {
  const document = sourceWithMentions();
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed. Transfer to @specialist now.";
  intake.prompt_mentions = [
    { start: 0, end: 10, text: "Help the c", kind: "participant", participant_ref: "specialist" },
    { start: 5, end: 15, text: "e caller s", kind: "participant", participant_ref: "specialist" },
  ];
  expect(validateSource(document.flowDefinition).map((issue) => issue.path)).toContainEqual(["participants", "intake", "prompt_mentions", "1"]);
});

test("malformed shapes, unknown fields and out-of-bounds fail", () => {
  const document = sourceWithMentions();
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed. Transfer to @specialist now.";
  const base = { start: 0, end: 5, text: "Help ", kind: "participant", participant_ref: "specialist" };
  const Paths = (mentions: unknown[]) => {
    (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = mentions;
    return validateSource(document.flowDefinition).map((issue) => issue.path);
  };
  expect(Paths([{ ...base, start: -1 }])).toContainEqual(["participants", "intake", "prompt_mentions", "0", "start"]);
  expect(Paths([{ ...base, end: 1.5 }])).toContainEqual(["participants", "intake", "prompt_mentions", "0", "end"]);
  expect(Paths([{ ...base, end: 9999 }])).toContainEqual(["participants", "intake", "prompt_mentions", "0"]);
  expect(Paths([{ ...base, extra: 1 }])).toContainEqual(["participants", "intake", "prompt_mentions", "0", "extra"]);
  expect(Paths([{ ...base, section: "case" }])).toContainEqual(["participants", "intake", "prompt_mentions", "0", "section"]);
});

test("historical schemas are rejected on schema_version", () => {
  const document = sourceWithMentions();
  expect(() => parseSource(JSON.stringify({ ...document.flowDefinition, schema_version: "20261004.01" }))).toThrow(/schema version/i);
});

test("participant labels reject bad spelling and outgoing callee", () => {
  const document = sourceWithMentions();
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed. Transfer to @specialist now.";
  const start = new TextEncoder().encode(intake.prompt.slice(0, intake.prompt.indexOf("@specialist"))).length;
  const badLabels = ["@specialist ", "@", "@\uFEFFx", "@a\u0007b"];
  for (const text of badLabels) {
    (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
      { start, end: start + new TextEncoder().encode(text).length, text, kind: "participant", participant_ref: "specialist" },
    ];
    expect(validateSource(document.flowDefinition).map((issue) => issue.path)).toContainEqual(["participants", "intake", "prompt_mentions", "0", "text"]);
  }
  const outgoing = parseSource(JSON.stringify({ schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    outgoing_call: { callee: "callee", handled_by: "intake" },
    participants: {
      callee: { type: "human", connection: { service: "twilio", mode: "dial", admission: "start_call", number: "+15551234567" } },
      intake: { type: "agent", prompt: "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed. Transfer to @callee now.", transfers: ["callee"] },
    },
    call_variables: { sections: {} } }));
  const agent = outgoing.flowDefinition.participants.intake!;
  if (agent.type !== "agent") throw new Error("expected agent");
  const prompt = agent.prompt as string;
  const at = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@callee"))).length;
  agent.prompt_mentions = [{ start: at, end: at + "@callee".length, text: "@callee", kind: "participant", participant_ref: "callee" }];
  expect(validateSource(outgoing.flowDefinition).map((issue) => issue.path)).toContainEqual(["participants", "intake", "prompt_mentions", "0", "participant_ref"]);
});

test("variable mentions require exact canonical text", () => {
  const cases = ["{{ case.status }}", '{{case["status"]}}'];
  for (const text of cases) {
    const document = sourceWithMentions();
    const intake = document.flowDefinition.participants.intake!;
    if (intake.type !== "agent") throw new Error("expected agent");
    const prefix = "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and check context ";
    const suffix = " today with extra words to pass the length requirement for prompts.";
    const prompt = `${prefix}${text}${suffix}`;
    const start = new TextEncoder().encode(prefix).length;
    intake.prompt = prompt;
    intake.variable_permissions = { case: ["read"] };
    (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
      { start, end: start + new TextEncoder().encode(text).length, text, kind: "variable", section: "case", field: "status" },
    ];
    expect(validateSource(document.flowDefinition).map((issue) => issue.path)).toContainEqual([
      "participants",
      "intake",
      "prompt_mentions",
      "0",
      "text",
    ]);
  }
});

test("dot notation beyond 128 chars must use bracket canonical form", () => {
  const long = "a".repeat(129);
  const dotText = `{{case.${long}}}`;
  const bracketText = `{{case["${long}"]}}`;
  const build = (text: string) => {
    const document = parseSource(JSON.stringify({ schema_version: "20261128.01",
      defaults: { model_type: "llm", capabilities: {
        model_inference: { provider: "fixture", model: "test" },
        text_to_speech: { provider: "morse", model: "morse" },
        speech_to_text: { provider: "morse", model: "morse" },
      } },
      incoming_call: { caller: "caller", handled_by: "intake" },
      participants: {
        caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
        intake: { type: "agent", prompt: "", transfers: ["specialist"] },
        specialist: { type: "human", connection: { service: "web", mode: "receive", admission: "transfer" } },
      },
      call_variables: { sections: { case: { schema: { type: "object", properties: { [long]: { type: "string" } } } } } } }));
    const intake = document.flowDefinition.participants.intake!;
    if (intake.type !== "agent") throw new Error("expected agent");
    const prefix = "Help the caller schedule an appointment with a very long context value for testing dot-safe limits ";
    const suffix = " today with extra words to pass the length requirement for prompts.";
    const prompt = `${prefix}${text}${suffix}`;
    const start = new TextEncoder().encode(prefix).length;
    intake.prompt = prompt;
    intake.variable_permissions = { case: ["read"] };
    (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
      { start, end: start + new TextEncoder().encode(text).length, text, kind: "variable", section: "case", field: long },
    ];
    return document;
  };
  expect(validateSource(build(dotText).flowDefinition).map((issue) => issue.path)).toContainEqual([
    "participants",
    "intake",
    "prompt_mentions",
    "0",
    "text",
  ]);
  expect(validateSource(build(bracketText).flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);
});

test("unpaired surrogates and split boundaries fail", () => {
  const document = sourceWithMentions();
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = "héllo";
  (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
    { start: 2, end: 5, text: "x", kind: "participant", participant_ref: "specialist" },
  ];
  expect(validateSource(document.flowDefinition).map((issue) => issue.path)).toContainEqual(["participants", "intake", "prompt_mentions", "0"]);
  const lone = sourceWithMentions();
  const target = lone.flowDefinition.participants.intake!;
  if (target.type !== "agent") throw new Error("expected agent");
  target.prompt = "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and use lone surrogate \uD800 today for testing.";
  (target as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
    { start: 0, end: 4, text: "Help", kind: "participant", participant_ref: "specialist" },
  ];
  expect(validateSource(lone.flowDefinition).length).toBeGreaterThan(0);
});
