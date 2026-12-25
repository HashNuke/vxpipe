import { useState } from "react";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { editorFixture } from "./editorFixtures";
import { parseSource, serializeSource } from "./source";
import { createEditorState, editorReducer, isDirty } from "./editor-state";
import { retainBackendIssue } from "./issues";
import { SourceView } from "./source-view";
import { VariablesPanel } from "./variables-panel";
import { validateSource } from "./validation";

afterEach(cleanup);
const json = JSON.stringify({ ...editorFixture.flowDefinition, call_variables: { sections: {
  ...editorFixture.flowDefinition.call_variables?.sections,
  account: { schema: { type: "object", properties: { id: { type: "integer", enum: ["INTEGER_A", "INTEGER_B"], minimum: "INTEGER_A" } } } },
} } }).replaceAll('"INTEGER_A"', "9007199254740992").replaceAll('"INTEGER_B"', "9007199254740993");

test("source parsing, validation, revision tracking and export preserve distinct large integers", () => {
  const document = parseSource(json);
  expect(serializeSource(document)).toContain("9007199254740993");
  expect(validateSource(document.flowDefinition)).toEqual([]);
  let state = createEditorState({ document, saved: { flowId: "large", revision: 1, publishedRevision: null } });
  expect(isDirty(state)).toBe(false);
  const issue = { code: "invalid_flow", path: ["call_variables"], reason: "Example error" };
  const next = { ...document, flowDefinition: { ...document.flowDefinition, name: "Renamed" } };
  expect(retainBackendIssue(issue, document.flowDefinition, next.flowDefinition)).toEqual(issue);
  state = editorReducer(state, { type: "edit", document: next });
  expect(isDirty(state)).toBe(true);
  state = editorReducer(state, { type: "start", action: "save" });
  expect(state.pending).toBeDefined();
  expect(serializeSource({ ...document, flowDefinition: state.pending!.flowDefinition })).toContain("9007199254740993");
  state = editorReducer(state, { type: "complete", id: state.pending!.id, result: { status: 201, flowId: "large", revision: 2 } });
  expect(isDirty(state)).toBe(false);
  render(<SourceView open onOpenChange={() => {}} flowDefinition={state.document.flowDefinition} onFeedback={() => {}} />);
  expect(screen.getByRole("textbox", { name: "Flow JSON" })).toHaveValue(serializeSource(state.document));
});

test.each(["-9007199254740993", "999999999999999999999999999999999999", "9007199254740991"])("nested option integer %s stays numeric and exact", (integer) => {
  const raw = JSON.stringify({ ...editorFixture.flowDefinition, defaults: { model_type: "llm", capabilities: { model_inference: {
    provider: "google", model: "gemini-2.5-flash", options: { values: ["EXACT"], label: "9007199254740993" },
  }, text_to_speech: { provider: "morse", model: "morse" }, speech_to_text: { provider: "morse", model: "morse" } } } }).replace('"EXACT"', integer);
  const serialized = serializeSource(parseSource(raw));
  expect(serialized).toContain(`\n            ${integer}\n`);
  expect(serialized).toContain('"label": "9007199254740993"');
});

test("enum tags preserve large integers and hidden bounds without rounding", () => {
  function Harness() {
    const [document, onChange] = useState(() => parseSource(json));
    return <><VariablesPanel document={document} onChange={onChange} /><output data-testid="source">{serializeSource(document)}</output></>;
  }
  render(<Harness />);
  fireEvent.click(screen.getByRole("button", { name: "Edit account / id" }));
  expect(screen.getByText("9007199254740993")).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Remove valid value 9007199254740993" }));
  const field = screen.getByRole("textbox", { name: "account / id valid values" });
  fireEvent.change(field, { target: { value: "9007199254740995" } });
  fireEvent.keyDown(field, { key: "Enter" });
  expect(screen.queryByRole("spinbutton")).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Save variable" }));
  const flowDefinition = screen.getByTestId("source").textContent!;
  expect(flowDefinition).toContain("9007199254740995");
  expect(flowDefinition).toContain('"minimum": 9007199254740992');
  expect(validateSource(parseSource(flowDefinition).flowDefinition)).toEqual([]);
});

test("large non-negative schema length limits remain valid, but negative limits are rejected", () => {
  const raw = json.replace('"minimum":9007199254740992', '"maxLength":9007199254740993');
  expect(validateSource(parseSource(raw).flowDefinition)).toEqual([]);
  expect(validateSource(parseSource(raw.replace('"maxLength":9007199254740993', '"maxLength":-9007199254740993')).flowDefinition))
    .toContainEqual(expect.objectContaining({ path: ["call_variables", "sections", "account", "schema", "properties", "id", "maxLength"] }));
});

test.each(["9007199254740991.1", "3.0", "3e0"])("raw allocation counter %s requires a JSON integer token", (token) => {
  const raw = JSON.stringify({ ...editorFixture.flowDefinition, participant_key_sequence: "COUNTER" }).replace('"COUNTER"', token);
  expect(() => parseSource(raw)).toThrow(/participant_key_sequence/);
});

test("Entry wait requires a JSON integer token before rounding", () => {
  const raw = JSON.stringify({ ...editorFixture.flowDefinition, participants: {
    ...editorFixture.flowDefinition.participants, __entry__: { type: "entry", wait_for_key_ms: 7000 },
  } }).replace('"wait_for_key_ms":7000', '"wait_for_key_ms":7000.0');
  expect(() => parseSource(raw)).toThrow(/wait_for_key_ms/);
});

test.each(["flow", "participant"])("raw %s JSON rejects fractional mention byte offsets before rounding", async (scope) => {
  const { applyJson } = await import("./json-edits");
  const participant = { ...editorFixture.flowDefinition.participants.intake,
    prompt: "See @specialist. " + "Make sure the caller understands the next steps. ".repeat(3),
    prompt_mentions: [{ start: 4, end: 15, text: "@specialist", kind: "participant", participant_ref: "specialist" }] };
  const flow = { ...editorFixture.flowDefinition, participants: { ...editorFixture.flowDefinition.participants, intake: participant } };
  const raw = JSON.stringify(scope === "flow" ? flow : participant).replace('"start":4', '"start":4.0');
  expect(() => applyJson(editorFixture, raw, scope === "flow" ? undefined : "intake")).toThrow(/prompt_mentions.*start/);
});
