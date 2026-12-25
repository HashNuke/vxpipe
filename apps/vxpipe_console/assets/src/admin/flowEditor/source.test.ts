/// <reference types="vite/client" />
import { expect, test } from "vitest";
import { parseSource, serializeSource } from "./source";
import { projectGraph } from "./graph";

const examples = import.meta.glob<string>("../../../../../../examples/flows/*.json", {
  eager: true, query: "?raw", import: "default",
});

for (const [name, flowDefinition] of Object.entries(examples)) {
  test(`${name} round-trips through the canvas without changing its JSON value`, () => {
    const document = parseSource(flowDefinition);
    const graph = projectGraph(document);
    expect(document.readOnly).toBe(false);
    expect(graph.nodes.length).toBeGreaterThan(1);
    expect(JSON.parse(serializeSource(document))).toEqual(JSON.parse(flowDefinition));
    expect(serializeSource(document)).not.toContain('"position"');
  });
}

test("historical schemas are rejected on schema_version", () => {
  for (const version of ["20260915.01", "20261004.01", "20261125.01"]) {
    const flowDefinition = {schema_version: version, entry_caller: "caller", entry_receiver: "assistant", participants: {
      caller: {type: "human", connection: {service: "web", mode: "receive", admission: "start_call"}},
      assistant: {type: "agent", prompt: "Help."},
    }};
    expect(() => parseSource(JSON.stringify(flowDefinition))).toThrow(/schema version/i);
  }
});

test("graph order follows transfers with entry, agents, then human destinations", () => {
  const document = parseSource(JSON.stringify({schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    incoming_call: {caller: "caller", handled_by: "reception"}, participants: {
    caller: {type: "human", connection: {service: "web", mode: "receive", admission: "start_call"}},
    human: {type: "human", connection: {service: "phone", mode: "dial", number: "+15550001000"}},
    unrelated: {type: "agent", prompt: "Wait."},
    specialist: {type: "agent", prompt: "Help.", transfers: ["human"]},
    reception: {type: "agent", prompt: "Welcome.", transfers: ["specialist", "human"]},
  }}));
  const graph = projectGraph(document);
  expect(graph.nodes.map((node) => node.participantKey)).toEqual(["caller", "reception", "specialist", "unrelated", "human"]);
  expect(graph.edges.map((edge) => [edge.source, edge.target])).toEqual([
    ["$entry", "reception"], ["reception", "specialist"], ["reception", "human"], ["specialist", "human"],
  ]);
  expect(projectGraph(document)).toEqual(graph);
  expect(graph.nodes[0]?.locked).toBe(true);
});

test("unknown versions and non-document JSON do not get silently normalized", () => {
  for (const value of ["null", "[]", '{"schema_version":"future","participants":{}}']) {
    expect(() => parseSource(value)).toThrow();
  }
});
