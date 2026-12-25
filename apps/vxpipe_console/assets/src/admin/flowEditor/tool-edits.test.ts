import { expect, test } from "vitest";
import { editorFixture } from "./editorFixtures";
import { addTools, setTool } from "./tool-edits";

test("editing a tool keeps its visibility when renaming and preserves other tools", () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.tool_visibility_overrides = { intake: { availability: "full" } };
  const next = setTool(initial, "intake", "availability", "__proto__", { type: "mcp", integration: "calendar", tool: "slots", conversation_mode: "non_blocking" });
  expect(next.flowDefinition.participants.intake).toMatchObject({ tools: { ["__proto__"]: { type: "mcp", integration: "calendar", tool: "slots", conversation_mode: "non_blocking" } } });
  expect(Object.hasOwn(next.flowDefinition.tool_visibility_overrides!.intake!, "__proto__")).toBe(true);
  expect(next.flowDefinition.tool_visibility_overrides!.intake!.__proto__).toBe("full");
  expect(next.flowDefinition.tool_visibility_overrides!.intake).not.toHaveProperty("availability");
  expect(initial.flowDefinition.tool_visibility_overrides!.intake).toEqual({ availability: "full" });
});
test("tool additions reject reserved keys, collisions and host aliases without changing source", () => {
  for (const name of ["transfer", "read_variables", "update_variables", "update_variable", "bad name", "availability"]) {
    expect(() => setTool(editorFixture, "intake", undefined, name, { type: "platform", tool: "hangup" })).toThrow();
  }
  expect(() => setTool(editorFixture, "intake", undefined, "alias", { type: "host", tool: "registered" })).toThrow("registered name");
  expect(() => setTool({ ...editorFixture, readOnly: true }, "intake", undefined, "hangup", { type: "platform", tool: "hangup" })).toThrow("read-only");
  expect(() => setTool(editorFixture, "intake", "missing", "hangup", { type: "platform", tool: "hangup" })).toThrow("no longer exists");
});

test("a renamed tool's visibility replaces an obsolete override at its new key", () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.tool_visibility_overrides = { intake: { availability: "full", renamed: "hidden" } };
  const next = setTool(initial, "intake", "availability", "renamed", { type: "platform", tool: "hangup" });
  expect(next.flowDefinition.tool_visibility_overrides!.intake).toEqual({ renamed: "full" });
});

test("new registrations use exact built-in names and deterministic MCP names regardless of addition order", () => {
  const choices = [
    { type: "mcp" as const, integration: "calendar", tool: "lookup" },
    { type: "mcp" as const, integration: "support", tool: "lookup" },
    { type: "platform" as const, tool: "hangup" },
  ];
  const first = addTools(editorFixture, "intake", choices);
  const reverse = addTools(editorFixture, "intake", [...choices].reverse());
  expect(first.flowDefinition.participants.intake).toEqual(reverse.flowDefinition.participants.intake);
  expect(first.flowDefinition.participants.intake).toMatchObject({ tools: {
    calendar__lookup: { type: "mcp", integration: "calendar", tool: "lookup" },
    support__lookup: { type: "mcp", integration: "support", tool: "lookup" },
    hangup: { type: "platform", tool: "hangup" },
  } });
});
test("ambiguous, duplicate or oversized registered names fail atomically instead of inventing aliases", () => {
  expect(() => addTools(editorFixture, "intake", [
    { type: "mcp", integration: "a__b", tool: "c" },
    { type: "mcp", integration: "a", tool: "b__c" },
  ])).toThrow(/already exists/);
  expect(() => addTools(editorFixture, "intake", [
    { type: "mcp", integration: "calendar", tool: "x".repeat(128) },
  ])).toThrow(/64/);
  expect(() => addTools(editorFixture, "intake", [
    { type: "platform", tool: "hangup" }, { type: "host", tool: "availability" },
  ])).toThrow();
  expect(editorFixture.flowDefinition.participants.intake).not.toHaveProperty("tools.hangup");
});

test("new MCP names fit provider constraints without rewriting the integration or remote tool name", () => {
  const tool = "x".repeat(54);
  const next = addTools(editorFixture, "intake", [{ type: "mcp", integration: "calendar", tool }]);
  expect(next.flowDefinition.participants.intake).toMatchObject({ tools: { [`calendar__${tool}`]: { type: "mcp", integration: "calendar", tool } } });
  for (const selection of [
    { type: "mcp" as const, integration: "calendar", tool: "x".repeat(55) },
    { type: "mcp" as const, integration: "123calendar", tool: "find_slots" },
    { type: "mcp" as const, integration: "calendar", tool: "find--slots" },
    { type: "mcp" as const, integration: "calendar", tool: "find_slots-" },
  ]) expect(() => addTools(editorFixture, "intake", [selection])).toThrow();
});

test("renaming a tool rewrites its bound occurrences and ranges atomically", () => {
  const initial = structuredClone(editorFixture);
  const intake = initial.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = "Use @tool:hangup now with extra words to pass the length requirement for prompts.";
  const start = new TextEncoder().encode("Use ").length;
  intake.prompt_mentions = [
    { start, end: start + "@tool:hangup".length, text: "@tool:hangup", kind: "tool", tool_ref: "hangup", target: { type: "platform", tool: "hangup" } },
  ];
  intake.tools = { hangup: { type: "platform", tool: "hangup" } };
  // Alias-only rename keeps selection identity, so bound occurrences rewrite.
  const next = setTool(initial, "intake", "hangup", "end_call", { type: "platform", tool: "hangup" });
  expect(next.flowDefinition.participants.intake).toMatchObject({ tools: { end_call: { type: "platform", tool: "hangup" } } });
  const agent = next.flowDefinition.participants.intake!;
  if (agent.type !== "agent") throw new Error("expected agent");
  expect(agent.prompt).toBe("Use @tool:end_call now with extra words to pass the length requirement for prompts.");
  expect(agent.prompt_mentions).toEqual([
    { start, end: start + "@tool:end_call".length, text: "@tool:end_call", kind: "tool", tool_ref: "end_call", target: { type: "platform", tool: "hangup" } },
  ]);
  expect(initial.flowDefinition.participants.intake).toMatchObject({ tools: { hangup: { type: "platform", tool: "hangup" } } });
});

test("renaming leaves mismatched tool targets for repair instead of rewriting", () => {
  const initial = structuredClone(editorFixture);
  const intake = initial.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = "Use @tool:availability now.";
  const start = new TextEncoder().encode("Use ").length;
  intake.prompt_mentions = [
    { start, end: start + "@tool:availability".length, text: "@tool:availability", kind: "tool", tool_ref: "availability", target: { type: "mcp", integration: "calendar", tool: "slots" } },
  ];
  const next = setTool(initial, "intake", "availability", "renamed", { type: "platform", tool: "hangup" });
  const agent = next.flowDefinition.participants.intake!;
  if (agent.type !== "agent") throw new Error("expected agent");
  expect(agent.prompt).toBe("Use @tool:availability now.");
  expect(agent.prompt_mentions).toEqual([
    { start, end: start + "@tool:availability".length, text: "@tool:availability", kind: "tool", tool_ref: "availability", target: { type: "mcp", integration: "calendar", tool: "slots" } },
  ]);
});

test("changing target identity while renaming leaves occurrences stale", () => {
  const initial = structuredClone(editorFixture);
  const intake = initial.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = "Use @tool:lookup now with extra words to pass the length requirement for prompts.";
  const start = new TextEncoder().encode("Use ").length;
  intake.prompt_mentions = [
    { start, end: start + "@tool:lookup".length, text: "@tool:lookup", kind: "tool", tool_ref: "lookup", target: { type: "mcp", integration: "calendar", tool: "find_slots" } },
  ];
  intake.tools = { lookup: { type: "mcp", integration: "calendar", tool: "find_slots" } };
  const next = setTool(initial, "intake", "lookup", "slots", { type: "mcp", integration: "calendar", tool: "other" });
  const agent = next.flowDefinition.participants.intake!;
  if (agent.type !== "agent") throw new Error("expected agent");
  expect(agent.prompt).toBe("Use @tool:lookup now with extra words to pass the length requirement for prompts.");
  expect(agent.prompt_mentions).toEqual([
    { start, end: start + "@tool:lookup".length, text: "@tool:lookup", kind: "tool", tool_ref: "lookup", target: { type: "mcp", integration: "calendar", tool: "find_slots" } },
  ]);
});

test("alias-only rename rewrites occurrences when identity stays the same", () => {
  const initial = structuredClone(editorFixture);
  const intake = initial.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = "Use @tool:lookup now with extra words to pass the length requirement for prompts.";
  const start = new TextEncoder().encode("Use ").length;
  intake.prompt_mentions = [
    { start, end: start + "@tool:lookup".length, text: "@tool:lookup", kind: "tool", tool_ref: "lookup", target: { type: "mcp", integration: "calendar", tool: "find_slots" } },
  ];
  intake.tools = { lookup: { type: "mcp", integration: "calendar", tool: "find_slots" } };
  const next = setTool(initial, "intake", "lookup", "slots", { type: "mcp", integration: "calendar", tool: "find_slots" });
  const agent = next.flowDefinition.participants.intake!;
  if (agent.type !== "agent") throw new Error("expected agent");
  expect(agent.prompt).toBe("Use @tool:slots now with extra words to pass the length requirement for prompts.");
  expect(agent.prompt_mentions).toEqual([
    { start, end: start + "@tool:slots".length, text: "@tool:slots", kind: "tool", tool_ref: "slots", target: { type: "mcp", integration: "calendar", tool: "find_slots" } },
  ]);
});

test("key order in stored targets still matches for alias rewrites", () => {
  const initial = structuredClone(editorFixture);
  const intake = initial.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = "Use @tool:lookup now with extra words to pass the length requirement for prompts.";
  const start = new TextEncoder().encode("Use ").length;
  const reordered = { tool: "find_slots", integration: "calendar", type: "mcp" } as unknown as { type: "mcp"; integration: string; tool: string };
  intake.prompt_mentions = [
    { start, end: start + "@tool:lookup".length, text: "@tool:lookup", kind: "tool", tool_ref: "lookup", target: reordered },
  ];
  intake.tools = { lookup: { type: "mcp", integration: "calendar", tool: "find_slots" } };
  const next = setTool(initial, "intake", "lookup", "slots", { type: "mcp", integration: "calendar", tool: "find_slots" });
  const agent = next.flowDefinition.participants.intake!;
  if (agent.type !== "agent") throw new Error("expected agent");
  expect(agent.prompt).toBe("Use @tool:slots now with extra words to pass the length requirement for prompts.");
});

test("unrelated tool edits preserve prompt byte snapshots", () => {
  const initial = structuredClone(editorFixture);
  const intake = initial.flowDefinition.participants.intake!;
  if (intake.type !== "agent") throw new Error("expected agent");
  intake.prompt = "Use @tool:lookup now with extra words to pass the length requirement for prompts.";
  const start = new TextEncoder().encode("Use ").length;
  const mentions = [
    { start, end: start + "@tool:lookup".length, text: "@tool:lookup", kind: "tool" as const, tool_ref: "lookup", target: { type: "mcp" as const, integration: "calendar", tool: "find_slots" } },
  ];
  intake.prompt_mentions = mentions;
  intake.tools = { lookup: { type: "mcp", integration: "calendar", tool: "find_slots" } };
  const beforePrompt = intake.prompt;
  const beforeMentions = intake.prompt_mentions;
  const next = setTool(initial, "intake", "lookup", "slots", { type: "mcp", integration: "calendar", tool: "other" });
  const agent = next.flowDefinition.participants.intake!;
  if (agent.type !== "agent") throw new Error("expected agent");
  expect(agent.prompt).toBe(beforePrompt);
  expect(JSON.stringify(agent.prompt_mentions)).toBe(JSON.stringify(beforeMentions));
});
