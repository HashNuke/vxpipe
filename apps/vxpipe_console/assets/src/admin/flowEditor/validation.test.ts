import { expect, test } from "vitest";
import fixture from "../../../../../../examples/contracts/flow-editor-validation.json";
import { validateSource } from "./validation";

type Change = { path: string[]; value?: unknown; delete?: boolean; repeat?: number };
function changed(base: unknown, changes: Change[]) {
  const flowDefinition = structuredClone(base) as Record<string, unknown>;
  for (const change of changes) {
    let owner = flowDefinition;
    for (const key of change.path.slice(0, -1)) owner = (owner[key] ??= {}) as Record<string, unknown>;
    const key = change.path.at(-1)!;
    if (change.delete) delete owner[key];
    else owner[key] = change.repeat ? String(change.value).repeat(change.repeat) : structuredClone(change.value);
  }
  return flowDefinition;
}

for (const scenario of fixture.cases) {
  test(`backend path contract: ${scenario.name}`, () => {
    const flowDefinition = changed(fixture.bases[scenario.base as keyof typeof fixture.bases], scenario.changes);
    const original = structuredClone(flowDefinition);
    const issues = validateSource(flowDefinition);
    if (scenario.expected_path === null) expect(issues).toEqual([]);
    else expect(issues).toEqual(expect.arrayContaining([expect.objectContaining({ code: "invalid_flow", path: scenario.expected_path })]));
    expect(flowDefinition).toEqual(original);
  });
}

test("client validation accumulates independent errors without echoing submitted values", () => {
  const flowDefinition = changed(fixture.bases.incoming, [{path: ["participants", "assistant", "prompt"], value: ""}, {path: ["name"], value: "private-secret".repeat(100)}]);
  const issues = validateSource(flowDefinition);
  expect(issues.map((issue) => issue.path)).toEqual(expect.arrayContaining([["name"], ["participants", "assistant", "prompt"]]));
  expect(JSON.stringify(issues)).not.toContain("private-secret");
});

test("variable nullable overrides accept booleans without exposing them as UI fields", () => {
  const path = ["call_variables", "sections", "contact", "schema"];
  const schema = { type: "object", properties: { name: { type: "string", nullable: false } } };
  const flowDefinition = changed(fixture.bases.incoming, [{ path, value: schema }]);
  expect(validateSource(flowDefinition)).toEqual([]);
  const invalid = changed(flowDefinition, [{ path: [...path, "properties", "name", "nullable"], value: "yes" }]);
  expect(validateSource(invalid)).toEqual(expect.arrayContaining([expect.objectContaining({ path: [...path, "properties", "name", "nullable"], reason: "must be a boolean" })]));
});

test.each(["", " ".repeat(120), "a".repeat(99), "🙂".repeat(99)])("short prompts give actionable guidance (%s)", (prompt) => {
  const flowDefinition = changed(fixture.bases.incoming, [{ path: ["participants", "assistant", "prompt"], value: prompt }]);
  expect(validateSource(flowDefinition)).toContainEqual(expect.objectContaining({
    path: ["participants", "assistant", "prompt"], reason: "Write at least 100 characters of instructions for this agent.",
  }));
});

test.each(["a".repeat(100), "🙂".repeat(100)])("100-character prompts are accepted (%s)", (prompt) => {
  const flowDefinition = changed(fixture.bases.incoming, [{ path: ["participants", "assistant", "prompt"], value: prompt }]);
  expect(validateSource(flowDefinition).filter((issue) => issue.path.at(-1) === "prompt")).toEqual([]);
});

test("a participant name must contain well-formed Unicode", () => {
  const path = ["participants", "assistant", "name"];
  const flowDefinition = changed(fixture.bases.incoming, [
    { path: ["schema_version"], value: "20261128.01" }, { path, value: "\uD800" },
  ]);
  expect(validateSource(flowDefinition)).toContainEqual(expect.objectContaining({path}));
});

test.each([
  ["{{ missing.name }}", "must use declared variable paths and standard Liquid filters"],
  ["{{ contact.name", "must be a valid Liquid briefing template"],
  ["{% render 'partial' %}", "must not render other templates"],
])("private briefing reports %s on its own field", (value, reason) => {
  const path = ["participants", "support", "transfer_notice"];
  expect(validateSource(changed(fixture.bases.incoming, [{ path, value }]))).toContainEqual({ code: "invalid_flow", path, reason });
});

test("a notice on a start-call human cannot block saving the draft", () => {
  const path = ["participants", "caller", "transfer_notice"];
  const flowDefinition = changed(fixture.bases.incoming, [{ path, value: "{{ unclosed" }]);
  expect(validateSource(flowDefinition)).toEqual([]);
});

test("briefing interpolation accepts quoted tag delimiters and flags bare undeclared names", () => {
  const path = ["participants", "support", "transfer_notice"];
  for (const value of ["{{ '{%' }}", "{{ false }}", "{{ 1.5 }}"]) {
    expect(validateSource(changed(fixture.bases.incoming, [{ path, value }]))).toEqual([]);
  }
  expect(validateSource(changed(fixture.bases.incoming, [{ path, value: "{{ missing }}" }]))).toContainEqual(
    expect.objectContaining({ path, reason: "must use declared variable paths and standard Liquid filters" }),
  );
});

test("keypad issues follow keypad order across presser groups", () => {
  const path = ["participants", "support", "keypad_actions"];
  const target = { type: "transfer", participant: "missing" };
  const groups = { self: { "1": target, "0": target }, caller: { "#": target, "1": target, "*": target } };
  const flowDefinition = changed(fixture.bases.keypad, [{ path, value: groups }]);
  expect(validateSource(flowDefinition).map(issue => issue.path.slice(3))).toEqual([
    ["caller", "1", "participant"], ["self", "1", "participant"], ["self", "0", "participant"],
    ["caller", "*", "participant"], ["caller", "#", "participant"],
  ]);
});
