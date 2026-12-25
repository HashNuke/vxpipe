import { expect, test } from "vitest";
import type { FlowDefinition } from "./types";
import type { ToolCatalog } from "./inspectorTypes";
import { promptToolOptions } from "./prompt-tools";

function baseSource(): FlowDefinition {
  return {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      intake: {
        type: "agent",
        prompt: "Help.",
        transfers: ["billing"],
        tools: {
          availability: { type: "host", tool: "availability" },
          hangup: { type: "platform", tool: "hangup" },
          lookup: { type: "mcp", integration: "calendar", tool: "find_slots" },
        },
        variable_permissions: { case: ["read", "write"] },
      },
      billing: { type: "human", connection: { service: "web", mode: "receive", admission: "transfer" } },
    },
    call_variables: { sections: { case: { schema: { type: "object", properties: {} } } } },
  };
}

const catalog: ToolCatalog = {
  mcpAvailable: true,
  integrationLabels: { calendar: "Calendar desk" },
  tools: [],
};

test("transfer option derives from configured destinations", () => {
  const options = promptToolOptions(baseSource(), "intake", catalog);
  expect(options).toContainEqual({ ref: "transfer", label: "transfer", target: { type: "participant_transfer" } });
});

test("transfer option disappears when destinations are gone", () => {
  const flowDefinition = baseSource();
  const agent = flowDefinition.participants.intake;
  if (agent?.type !== "agent") throw new Error("expected agent");
  agent.transfers = [];
  const options = promptToolOptions(flowDefinition, "intake", catalog);
  expect(options.some((option) => option.target.type === "participant_transfer")).toBe(false);
});

test("variable actions derive from actual grants", () => {
  const withBoth = promptToolOptions(baseSource(), "intake", catalog);
  expect(withBoth).toContainEqual({ ref: "read_variables", label: "read_variables", target: { type: "call_variable", tool: "read_variables" } });
  expect(withBoth).toContainEqual({ ref: "update_variables", label: "update_variables", target: { type: "call_variable", tool: "update_variables" } });
  expect(withBoth).toContainEqual({ ref: "update_variable", label: "update_variable", target: { type: "call_variable", tool: "update_variable" } });

  const flowDefinition = baseSource();
  const agent = flowDefinition.participants.intake;
  if (agent?.type !== "agent") throw new Error("expected agent");
  agent.variable_permissions = { case: ["read"] };
  const readOnly = promptToolOptions(flowDefinition, "intake", catalog);
  expect(readOnly.some((o) => o.ref === "read_variables")).toBe(true);
  expect(readOnly.some((o) => o.ref === "update_variables")).toBe(false);

  agent.variable_permissions = undefined;
  expect(promptToolOptions(flowDefinition, "intake", catalog).some((o) => o.target.type === "call_variable")).toBe(false);
});

test("mcp label uses integration display plus remote tool with a literal dot", () => {
  const options = promptToolOptions(baseSource(), "intake", catalog);
  expect(options).toContainEqual({
    ref: "lookup",
    label: "Calendar desk.find_slots",
    target: { type: "mcp", integration: "calendar", tool: "find_slots" },
  });
});

test("mcp label falls back to the saved integration id without a catalog", () => {
  const options = promptToolOptions(baseSource(), "intake", undefined);
  expect(options).toContainEqual({
    ref: "lookup",
    label: "calendar.find_slots",
    target: { type: "mcp", integration: "calendar", tool: "find_slots" },
  });
});

test("colliding remote names stay distinct by integration identity", () => {
  const flowDefinition = baseSource();
  const agent = flowDefinition.participants.intake;
  if (agent?.type !== "agent") throw new Error("expected agent");
  agent.tools = {
    one: { type: "mcp", integration: "alpha", tool: "Search" },
    two: { type: "mcp", integration: "beta", tool: "Search" },
  };
  const catalogBoth: ToolCatalog = { mcpAvailable: true, integrationLabels: { alpha: "Alpha", beta: "Beta" }, tools: [] };
  const options = promptToolOptions(flowDefinition, "intake", catalogBoth);
  expect(options).toContainEqual({ ref: "one", label: "Alpha.Search", target: { type: "mcp", integration: "alpha", tool: "Search" } });
  expect(options).toContainEqual({ ref: "two", label: "Beta.Search", target: { type: "mcp", integration: "beta", tool: "Search" } });
});

test("unknown participant returns no options", () => {
  expect(promptToolOptions(baseSource(), "missing", catalog)).toEqual([]);
});

test("platform idle aliases are excluded for speech agents but kept for llm", () => {
  const flowDefinition = baseSource();
  const agent = flowDefinition.participants.intake;
  if (agent?.type !== "agent") throw new Error("expected agent");
  agent.tools = {
    pause: { type: "platform", tool: "idle" },
    hangup: { type: "platform", tool: "hangup" },
  };
  agent.model_type = "speech_to_speech";
  const speech = promptToolOptions(flowDefinition, "intake", catalog);
  expect(speech.some((o) => o.ref === "pause")).toBe(false);
  expect(speech.some((o) => o.ref === "hangup")).toBe(true);

  agent.model_type = "llm";
  const llm = promptToolOptions(flowDefinition, "intake", catalog);
  expect(llm.some((o) => o.ref === "pause")).toBe(true);
});

test("platform idle exclusion follows the explicit effective type with harmless dormant bindings", () => {
  const flowDefinition = baseSource();
  const agent = flowDefinition.participants.intake;
  if (agent?.type !== "agent") throw new Error("expected agent");
  agent.tools = {
    pause: { type: "platform", tool: "idle" },
    hangup: { type: "platform", tool: "hangup" },
  };
  delete agent.model_type;
  agent.capabilities = { speech_to_speech: { provider: "test", model: "test" } };
  expect(promptToolOptions(flowDefinition, "intake", catalog).some((o) => o.ref === "pause")).toBe(true);

  delete agent.capabilities;
  flowDefinition.defaults = { model_type: "speech_to_speech", capabilities: {
    speech_to_speech: { provider: "test", model: "test" },
    speech_to_text: { provider: "morse", model: "morse" },
  } };
  expect(promptToolOptions(flowDefinition, "intake", catalog).some((o) => o.ref === "pause")).toBe(false);

  flowDefinition.defaults = { model_type: "llm", capabilities: {
    model_inference: { provider: "fixture", model: "test" },
    text_to_speech: { provider: "morse", model: "morse" },
    speech_to_text: { provider: "morse", model: "morse" },
    speech_to_speech: { provider: "test", model: "test" },
  } };
  expect(promptToolOptions(flowDefinition, "intake", catalog).some((o) => o.ref === "pause")).toBe(true);
});

test("variable inventory follows Binding.actions: any grant gives read, read+write gives writes", () => {
  const flowDefinition = baseSource();
  const agent = flowDefinition.participants.intake;
  if (agent?.type !== "agent") throw new Error("expected agent");

  agent.variable_permissions = { case: ["read", "write"] };
  const both = promptToolOptions(flowDefinition, "intake", catalog);
  expect(both.some((o) => o.ref === "read_variables")).toBe(true);
  expect(both.some((o) => o.ref === "update_variables")).toBe(true);
  expect(both.some((o) => o.ref === "update_variable")).toBe(true);

  agent.variable_permissions = { case: ["write", "read"] };
  const reordered = promptToolOptions(flowDefinition, "intake", catalog);
  expect(reordered.some((o) => o.ref === "read_variables")).toBe(true);
  expect(reordered.some((o) => o.ref === "update_variables")).toBe(true);

  agent.variable_permissions = { case: ["read"] };
  const readOnly = promptToolOptions(flowDefinition, "intake", catalog);
  expect(readOnly.some((o) => o.ref === "read_variables")).toBe(true);
  expect(readOnly.some((o) => o.ref === "update_variables")).toBe(false);
  expect(readOnly.some((o) => o.ref === "update_variable")).toBe(false);

  // Raw DTO edge: Binding.actions(read? = map_size>0, write? = any read_write).
  // A lone ["write"] still counts as a grant for read, but not for writes.
  (agent as unknown as { variable_permissions: Record<string, string[]> }).variable_permissions = { case: ["write"] };
  const writeOnly = promptToolOptions(flowDefinition, "intake", catalog);
  expect(writeOnly.some((o) => o.ref === "read_variables")).toBe(true);
  expect(writeOnly.some((o) => o.ref === "update_variables")).toBe(false);
});
