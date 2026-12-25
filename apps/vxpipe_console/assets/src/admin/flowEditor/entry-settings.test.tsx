import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { useState } from "react";
import { afterEach, expect, test } from "vitest";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { editorFixture } from "./editorFixtures";
import { FlowLevelInspector, type CallSettingsTab } from "./flow-level-inspector";
import { projectGraph } from "./graph";
import { keypadOptions } from "./keypad-actions";
import { addParticipant, addParticipantWithDefaults, isTransferDestination, removeParticipant, renameParticipant } from "./participants";
import { parseSource, serializeSource } from "./source";
import { validateSource } from "./validation";
import type { SourceIssue } from "./types";

afterEach(cleanup);
const transfer = (participant: string) => ({ type: "transfer", participant });
const menu = { type: "entry", keypad_actions: { caller: { "0": transfer("specialist") } } };
function fixture(entry?: object) {
  const flowDefinition = structuredClone(editorFixture.flowDefinition);
  return parseSource(JSON.stringify({ ...flowDefinition, schema_version: "20261128.01", participants: { ...flowDefinition.participants, ...(entry && { __entry__: entry }) } }));
}
function Harness({ initial = fixture(), tab, issues }: { initial?: ReturnType<typeof fixture>; tab?: CallSettingsTab; issues?: SourceIssue[] }) {
  const [document, onChange] = useState(initial);
  return <><FlowLevelInspector {...{ document, onChange, tab, issues }} catalog={modelCatalogFixture} lookups={{ telephonyServices: [] }} />
    <output data-testid="source">{serializeSource(document)}</output></>;
}
const saved = () => JSON.parse(screen.getByTestId("source").textContent!).participants.__entry__;
async function choose(label: string, option: string) {
  fireEvent.keyDown(screen.getByRole("combobox", { name: label }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: option }));
}

test("internal Entry is excluded from graph, destination and handler choices and participant allocation", async () => {
  const doc = fixture(menu);
  expect(projectGraph(doc).nodes.map(node => node.participantKey)).not.toContain("__entry__");
  expect(isTransferDestination(doc.flowDefinition, "__entry__")).toBe(false);
  expect(keypadOptions(doc, "__entry__").transfers.map(t => t.label)).toEqual(["intake", "specialist"]);
  expect(keypadOptions(doc, "intake").transfers.map(t => t.label)).toEqual(["specialist"]);
  const added = addParticipantWithDefaults(doc, "agent");
  expect(added.key).toBe("p1");
  expect(added.document.flowDefinition.participants.__entry__).toEqual(menu);
  render(<Harness initial={doc} />);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Handled by" }), { key: "ArrowDown" });
  expect(await screen.findByRole("option", { name: "intake" })).toBeVisible();
  expect(screen.queryByRole("option", { name: "__entry__" })).toBeNull();
});

test("Entry menu adds, edits and removes sorted caller transfers and conditional timeout settings", async () => {
  render(<Harness />);
  const region = within(screen.getByRole("region", { name: "Keypad" }));
  const wait = () => screen.queryByRole("spinbutton", { name: /Wait for a key/ });
  expect(wait()).toBeNull();
  expect(screen.queryByLabelText("If no key is pressed")).toBeNull();
  async function saveAction(button: string, key: string, target: string) {
    fireEvent.click(region.getByRole("button", { name: button }));
    const dialog = within(screen.getByRole("dialog"));
    expect(dialog.queryByText("Pressed by")).toBeNull();
    expect(dialog.queryByText("Variable")).toBeNull();
    fireEvent.click(dialog.getByRole("radio", { name: key }));
    fireEvent.click(dialog.getByRole("combobox"));
    fireEvent.click(await screen.findByRole("option", { name: target }));
    fireEvent.click(dialog.getByRole("button", { name: "Save" }));
  }
  await saveAction("Add", "0", "specialist");
  expect(wait()).toHaveValue(7);
  expect(screen.getByLabelText("If no key is pressed")).toHaveTextContent("Hang up");
  await saveAction("Add", "2", "intake");
  await saveAction("Edit Caller key 2", "1", "specialist");
  expect(region.getAllByRole("button", { name: /Edit Caller/ }).map(b => b.getAttribute("aria-label"))).toEqual(["Edit Caller key 1", "Edit Caller key 0"]);
  fireEvent.change(wait()!, { target: { value: "12.5" } });
  await choose("If no key is pressed", "Hand off to intake");
  expect(saved()).toEqual({ type: "entry", keypad_actions: { caller: { "1": transfer("specialist"), "0": transfer("specialist") } }, wait_for_key_ms: 12500, on_no_key: "handoff" });
  fireEvent.click(region.getByLabelText("Delete Caller key 0"));
  fireEvent.click(region.getByLabelText("Delete Caller key 1"));
  expect(wait()).toBeNull();
  expect(screen.queryByLabelText("If no key is pressed")).toBeNull();
  expect(saved()).toBeUndefined();
});

test("Record during Entry inherits by default and retains its denial through call-wide toggles", async () => {
  render(<Harness tab="media" />);
  const box = () => screen.queryByRole("checkbox", { name: "Record during Entry" });
  expect(box()).toBeNull();
  await choose("Record audio", "On");
  expect(box()).toBeChecked();
  fireEvent.click(box()!);
  expect(saved()).toEqual({ type: "entry", while_present: { record_audio: false } });
  await choose("Record audio", "Off");
  expect(box()).toBeNull();
  await choose("Record audio", "On");
  expect(box()).not.toBeChecked();
  fireEvent.click(box()!);
  expect(saved()).toBeUndefined();
});

test("renaming rewrites an Entry target and deleting flags its retained keypad row in Connection", () => {
  const renamed = renameParticipant(fixture(menu), "specialist", "billing");
  expect(renamed.flowDefinition.participants.__entry__?.keypad_actions?.caller?.["0"]).toEqual(transfer("billing"));
  const doc = removeParticipant(renamed, "billing");
  const issues = validateSource(doc.flowDefinition);
  render(<Harness initial={doc} issues={issues} />);
  expect(screen.getByRole("tab", { name: /^Connection/ })).toHaveAttribute("aria-description", "1 issue");
  expect(within(screen.getByRole("region", { name: "Keypad" })).getByText("Missing agent.")).toBeVisible();
});

test("Entry recording issues appear at the Media checkbox", () => {
  const doc = fixture(menu);
  doc.flowDefinition.media_policy = { record_audio: true };
  const path = ["participants", "__entry__", "while_present", "record_audio"];
  render(<Harness initial={doc} tab="media" issues={[{ path, reason: "Invalid recording choice", code: "invalid_flow" }]} />);
  expect(screen.getByRole("tab", { name: /^Media/ })).toHaveAttribute("aria-description", "1 issue");
  expect(screen.getByLabelText("Record during Entry")).toHaveAccessibleDescription("Invalid recording choice");
});

test("using Entry controls on an editable draft saves Entry under its supported schema", async () => {
  render(<Harness initial={editorFixture} tab="media" />);
  await choose("Record audio", "On");
  fireEvent.click(screen.getByLabelText("Record during Entry"));
  const doc = parseSource(screen.getByTestId("source").textContent!);
  expect(validateSource(doc.flowDefinition).filter(issue => issue.path[1] === "__entry__")).toEqual([]);
});

test("clearing the menu preserves the separate recording preference", () => {
  const initial = fixture({ ...menu, wait_for_key_ms: 4200, on_no_key: "handoff", while_present: { record_audio: false } });
  render(<Harness initial={initial} />);
  fireEvent.click(screen.getByLabelText("Delete Caller key 0"));
  expect(saved()).toEqual({ type: "entry", while_present: { record_audio: false } });
});

test("author key edits cannot allocate the internal Entry key", () => {
  const doc = fixture();
  expect(() => addParticipant(doc, "__entry__", "agent")).toThrow();
  expect(() => renameParticipant(doc, "intake", "__entry__")).toThrow();
});

test("clearing the recording override prunes an Entry that only has an empty caller menu", () => {
  const doc = fixture({ type: "entry", keypad_actions: { caller: {} }, while_present: { record_audio: false } });
  doc.flowDefinition.media_policy = { record_audio: true };
  render(<Harness initial={doc} tab="media" />);
  fireEvent.click(screen.getByLabelText("Record during Entry"));
  expect(saved()).toBeUndefined();
});
