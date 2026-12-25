import { expect, test } from "vitest";
import { parseSource } from "./source";
import { validateSource } from "./validation";
import {
  formatParticipantReference,
  formatToolReference,
  repointToolMentions,
  toByteMentions,
} from "./prompt-mentions";

function typedSource() {
  return parseSource(JSON.stringify({ schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    incoming_call: { caller: "caller", handled_by: "intake" },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      intake: { type: "agent", prompt: "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed. Transfer to @specialist.", transfers: ["specialist"] },
      specialist: { type: "human", connection: { service: "web", mode: "receive", admission: "transfer" } },
    },
    call_variables: { sections: { case: { schema: { type: "object", properties: { status: { type: "string" } } } } } } }));
}

function withMentions(prompt: string, mentions: unknown[]) {
  const document = typedSource();
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = prompt;
  (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = mentions;
  return document;
}

test("typed helpers format canonical tokens", () => {
  expect(formatParticipantReference("p5")).toBe("@participant:p5");
  expect(formatToolReference("transfer")).toBe("@tool:transfer");
});

test("qualified participant requires the exact token for its ref", () => {
  const prompt = "Use @participant:specialist today with extra words to pass the length requirement for prompts.";
  const start = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@participant:specialist"))).length;
  const text = "@participant:specialist";
  const document = withMentions(prompt, [
    { start, end: start + text.length, text, kind: "participant", syntax: "qualified", participant_ref: "specialist" },
  ]);
  expect(validateSource(document.flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);

  const bad = withMentions(prompt, [
    { start, end: start + text.length, text, kind: "participant", syntax: "qualified", participant_ref: "other" },
  ]);
  expect(validateSource(bad.flowDefinition).map((issue) => issue.path)).toContainEqual(["participants", "intake", "prompt_mentions", "0", "text"]);
});

test("legacy label that looks typed stays valid without syntax", () => {
  const prompt = "Use @participant:specialist today with extra words to pass the length requirement for prompts.";
  const start = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@participant:specialist"))).length;
  const text = "@participant:specialist";
  const document = withMentions(prompt, [
    { start, end: start + text.length, text, kind: "participant", participant_ref: "specialist" },
  ]);
  expect(validateSource(document.flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);
});

test("tool transfer binding validates and compiles", () => {
  const prompt = "Use @tool:transfer today with extra words to pass the length requirement for prompts and more context.";
  const start = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:transfer"))).length;
  const text = "@tool:transfer";
  const document = typedSource();
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = prompt;
  (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
    { start, end: start + text.length, text, kind: "tool", tool_ref: "transfer", target: { type: "participant_transfer" } },
  ];
  expect(validateSource(document.flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);
});

test("tool text must exactly match its ref", () => {
  const prompt = "Use @tool:transfer today with extra words to pass the length requirement for prompts and more context.";
  const start = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:transfer"))).length;
  const document = withMentions(prompt, [
    { start, end: start + "@tool:transfer".length, text: "@tool:transfer", kind: "tool", tool_ref: "other", target: { type: "participant_transfer" } },
  ]);
  expect(validateSource(document.flowDefinition).map((issue) => issue.path)).toContainEqual(["participants", "intake", "prompt_mentions", "0", "text"]);
});

test("tool target must match the enabled selection", () => {
  const prompt = "Use @tool:lookup today with extra words to pass the length requirement for prompts and more context here.";
  const start = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:lookup"))).length;
  const document = typedSource();
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = prompt;
  intake.tools = { lookup: { type: "mcp", integration: "calendar", tool: "find_slots" } };
  (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
    { start, end: start + "@tool:lookup".length, text: "@tool:lookup", kind: "tool", tool_ref: "lookup", target: { type: "mcp", integration: "calendar", tool: "find_slots" } },
  ];
  expect(validateSource(document.flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);

  const retargeted = typedSource();
  const agent = retargeted.flowDefinition.participants.intake!;
  if (agent.type !== "agent") throw new Error("expected agent");
  agent.prompt = prompt;
  agent.tools = { lookup: { type: "mcp", integration: "other", tool: "find_slots" } };
  (agent as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
    { start, end: start + "@tool:lookup".length, text: "@tool:lookup", kind: "tool", tool_ref: "lookup", target: { type: "mcp", integration: "calendar", tool: "find_slots" } },
  ];
  expect(validateSource(retargeted.flowDefinition).map((issue) => issue.path)).toContainEqual(["participants", "intake", "prompt_mentions", "0", "target"]);
});

test("losing transfer destinations and revoking grants fail tool bindings", () => {
  const prompt = "Use @tool:transfer and @tool:read_variables today with extra words to pass the length requirement.";
  const transferStart = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:transfer"))).length;
  const readStart = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:read_variables"))).length;
  const mentions = [
    { start: transferStart, end: transferStart + "@tool:transfer".length, text: "@tool:transfer", kind: "tool", tool_ref: "transfer", target: { type: "participant_transfer" } },
    { start: readStart, end: readStart + "@tool:read_variables".length, text: "@tool:read_variables", kind: "tool", tool_ref: "read_variables", target: { type: "call_variable", tool: "read_variables" } },
  ];
  const noTransfer = typedSource();
  const agent = noTransfer.flowDefinition.participants.intake!;
  if (agent.type !== "agent") throw new Error("expected agent");
  agent.prompt = prompt;
  agent.transfers = [];
  agent.variable_permissions = { case: ["read"] };
  (agent as unknown as { prompt_mentions: unknown[] }).prompt_mentions = structuredClone(mentions);
  expect(validateSource(noTransfer.flowDefinition).map((issue) => issue.path)).toContainEqual(["participants", "intake", "prompt_mentions", "0", "target"]);

  const noGrant = typedSource();
  const reader = noGrant.flowDefinition.participants.intake!;
  if (reader.type !== "agent") throw new Error("expected agent");
  reader.prompt = prompt;
  reader.variable_permissions = undefined;
  (reader as unknown as { prompt_mentions: unknown[] }).prompt_mentions = structuredClone(mentions);
  expect(validateSource(noGrant.flowDefinition).map((issue) => issue.path)).toContainEqual(["participants", "intake", "prompt_mentions", "1", "target"]);
});

test("toByteMentions preserves typed tool identity", () => {
  const prompt = "Use @tool:transfer now.";
  const mentions = toByteMentions(prompt, [
    { start: 4, end: 18, text: "@tool:transfer", kind: "tool", tool_ref: "transfer", target: { type: "participant_transfer" } },
  ]);
  expect(mentions).toEqual([
    { start: 4, end: 18, text: "@tool:transfer", kind: "tool", tool_ref: "transfer", target: { type: "participant_transfer" } },
  ]);
});

test("tool renames rewrite occurrences transactionally", () => {
  const prompt = "Use @tool:lookup now.";
  const mentions = toByteMentions(prompt, [
    { start: 4, end: 16, text: "@tool:lookup", kind: "tool", tool_ref: "lookup", target: { type: "mcp", integration: "calendar", tool: "find_slots" } },
  ]);
  const rewritten = repointToolMentions(prompt, mentions,
    (mention) => mention.kind === "tool" && mention.tool_ref === "lookup",
    { tool_ref: "slots", target: { type: "mcp", integration: "calendar", tool: "find_slots" } });
  expect(rewritten.prompt).toBe("Use @tool:slots now.");
  expect(rewritten.mentions).toEqual([
    { start: 4, end: 15, text: "@tool:slots", kind: "tool", tool_ref: "slots", target: { type: "mcp", integration: "calendar", tool: "find_slots" } },
  ]);
});

test("invalid tool target types are rejected without crashing", () => {
  const prompt = "Use @tool:lookup today with extra words to pass the length requirement for prompts and more context here.";
  const start = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:lookup"))).length;
  for (const target of [
    { type: "constructor", tool: "x" },
    { type: "__proto__", tool: "x" },
    { type: "toString", tool: "x" },
    { tool: "find_slots" },
    { type: "mcp", integration: "calendar" },
    { type: 42, tool: "x" },
    null,
    "mcp",
  ]) {
    const document = typedSource();
    const intake = document.flowDefinition.participants.intake!;
    if (intake.type !== "agent") throw new Error("expected agent");
    intake.prompt = prompt;
    (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
      { start, end: start + "@tool:lookup".length, text: "@tool:lookup", kind: "tool", tool_ref: "lookup", target },
    ];
    let issues: ReturnType<typeof validateSource> | undefined;
    expect(() => { issues = validateSource(document.flowDefinition); }).not.toThrow();
    expect(issues!.some((issue: { path: string[] }) => issue.path.includes("target"))).toBe(true);
  }
});

test("unmentioned platform idle selection remains accepted for speech agents", () => {
  for (const speech of [
    { model_type: "speech_to_speech" as const },
    { model_type: "speech_to_speech" as const, capabilities: { speech_to_speech: { provider: "test", model: "test" } } },
  ]) {
    const document = typedSource();
    const intake = document.flowDefinition.participants.intake!;
    if (intake.type !== "agent") throw new Error("expected agent");
    Object.assign(intake, speech);
    intake.tools = { pause: { type: "platform", tool: "idle" } };
    const issues = validateSource(document.flowDefinition);
    expect(issues.filter((issue) => issue.path.join(".").includes("tools.pause"))).toEqual([]);
  }

  const defaultsDocument = typedSource();
  const defaultsIntake = defaultsDocument.flowDefinition.participants.intake!;
  if (defaultsIntake.type !== "agent") throw new Error("expected agent");
  defaultsIntake.tools = { pause: { type: "platform", tool: "idle" } };
  defaultsDocument.flowDefinition.defaults = {
    model_type: "speech_to_speech",
    capabilities: {
      speech_to_speech: { provider: "test", model: "test" },
      speech_to_text: { provider: "morse", model: "morse" },
    },
  };
  expect(
    validateSource(defaultsDocument.flowDefinition).filter((issue) => issue.path.join(".").includes("tools.pause")),
  ).toEqual([]);
});

function idleMentionPrompt() {
  const prompt =
    "Pause with @tool:pause today with extra words to pass the length requirement for prompts and more context here for the agent.";
  const start = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:pause"))).length;
  return { prompt, start, text: "@tool:pause" };
}

function withIdleMention(document: ReturnType<typeof typedSource>, speech: Record<string, unknown>) {
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  Object.assign(intake, speech);
  intake.tools = { pause: { type: "platform", tool: "idle" } };
  const { prompt, start, text } = idleMentionPrompt();
  intake.prompt = prompt;
  (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
    {
      start,
      end: start + text.length,
      text,
      kind: "tool",
      tool_ref: "pause",
      target: { type: "platform", tool: "idle" },
    },
  ];
  return document;
}

test("platform idle mention is rejected for the explicit speech path with harmless dormant bindings", () => {
  for (const speech of [
    { model_type: "speech_to_speech" as const },
  ]) {
    const document = withIdleMention(typedSource(), speech);
    const issues = validateSource(document.flowDefinition);
    expect(issues.map((issue) => issue.path)).toContainEqual([
      "participants",
      "intake",
      "prompt_mentions",
      "0",
      "target",
    ]);
  }

  const dormant = withIdleMention(typedSource(), { capabilities: { speech_to_speech: { provider: "test", model: "test" } } });
  expect(validateSource(dormant.flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);

  const defaultsDocument = typedSource();
  const defaultsIntake = defaultsDocument.flowDefinition.participants.intake!;
  if (defaultsIntake.type !== "agent") throw new Error("expected agent");
  defaultsIntake.tools = { pause: { type: "platform", tool: "idle" } };
  const { prompt, start, text } = idleMentionPrompt();
  defaultsIntake.prompt = prompt;
  (defaultsIntake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
    {
      start,
      end: start + text.length,
      text,
      kind: "tool",
      tool_ref: "pause",
      target: { type: "platform", tool: "idle" },
    },
  ];
  defaultsDocument.flowDefinition.defaults = {
    model_type: "speech_to_speech",
    capabilities: {
      speech_to_speech: { provider: "test", model: "test" },
      speech_to_text: { provider: "morse", model: "morse" },
    },
  };
  expect(validateSource(defaultsDocument.flowDefinition).map((issue) => issue.path)).toContainEqual([
    "participants",
    "intake",
    "prompt_mentions",
    "0",
    "target",
  ]);

  const llm = withIdleMention(typedSource(), { model_type: "llm" as const });
  expect(
    validateSource(llm.flowDefinition).filter((issue) => issue.path.includes("prompt_mentions")),
  ).toEqual([]);
});

test("key order in tool target JSON does not change semantics", () => {
  const prompt = "Use @tool:lookup today with extra words to pass the length requirement for prompts and more context here.";
  const start = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:lookup"))).length;
  const document = typedSource();
  const intake = document.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = prompt;
  intake.tools = { lookup: { type: "mcp", integration: "calendar", tool: "find_slots" } };
  const reordered = { tool: "find_slots", integration: "calendar", type: "mcp" } as unknown as { type: "mcp"; integration: string; tool: string };
  (intake as unknown as { prompt_mentions: unknown[] }).prompt_mentions = [
    { start, end: start + "@tool:lookup".length, text: "@tool:lookup", kind: "tool", tool_ref: "lookup", target: reordered },
  ];
  expect(validateSource(document.flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);
});
