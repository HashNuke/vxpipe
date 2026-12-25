import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { IssueScope, UnplacedIssues } from "./issue-scope";
import { TextField } from "./editor-fields";
import type { SourceIssue } from "./types";
afterEach(cleanup);
const lookups = { telephonyServices: [], credentialNames: {}, mcpIntegrations: [] };
const issue: SourceIssue = { code: "invalid_flow", path: ["participants", "intake", "prompt"], reason: "Prompt is required" };
function Fields({ issues = [issue], request, showPrompt = true }: { showPrompt?: boolean; issues?: SourceIssue[]; request?: { id: number; path: string[] } }) {
  return <IssueScope issues={issues} request={request}><UnplacedIssues />{showPrompt && <TextField label="Prompt" path={issue.path} value="" onChange={vi.fn()} />}<TextField label="Other" path={["other"]} value="" onChange={vi.fn()} /></IssueScope>;
}
test("visible fields own their errors without duplicating the summary", () => {
  render(<Fields />);
  expect(screen.getByRole("textbox", { name: "Prompt" })).toHaveAttribute("aria-invalid", "true");
  expect(screen.getAllByText("Prompt is required")).length(1);
  expect(screen.queryByRole("region", { name: "Other issues in this tab" })).not.toBeInTheDocument();
});
test("Show focuses a field and does not steal focus again on edits", () => {
  const request = { id: 1, path: issue.path };
  const { rerender } = render(<Fields request={request} />);
  expect(screen.getByRole("textbox", { name: "Prompt" })).toHaveFocus();
  screen.getByRole("textbox", { name: "Other" }).focus();
  rerender(<Fields request={request} issues={[{ ...issue, reason: "New reason" }]} />);
  expect(screen.getByRole("textbox", { name: "Other" })).toHaveFocus();
});
test("collection errors use the nearest editable field and unrepresented errors use the tab summary", () => {
  const parent = { ...issue, path: ["participants", "intake"] };
  const absent = { ...issue, path: ["missing"], reason: "Missing setting" };
  const { rerender } = render(<Fields issues={[parent, absent]} request={{ id: 1, path: parent.path }} />);
  expect(screen.getByRole("textbox", { name: "Prompt" })).toHaveFocus();
  expect(screen.getByRole("textbox", { name: "Prompt" })).toHaveAccessibleDescription("Prompt is required");
  expect(screen.getByRole("region", { name: "Other issues in this tab" })).toHaveTextContent("Missing setting");
  rerender(<Fields issues={[parent, absent]} request={{ id: 2, path: absent.path }} />);
  expect(screen.getByRole("region", { name: "Other issues in this tab" })).toHaveFocus();
  fireEvent.change(screen.getByRole("textbox", { name: "Prompt" }), { target: { value: "help" } });
});

test("inspector badges count hidden-tab errors while inline messages follow the open tab", async () => {
  const { FlowLevelInspector } = await import("./flow-level-inspector");
  const { editorFixture } = await import("./editorFixtures");
  const { modelCatalogFixture } = await import("../modelCatalogFixtures");
  const problems = [{ ...issue, path: ["incoming_call", "handled_by"], reason: "Choose a handler" }, { ...issue, path: ["limits", "max_duration_ms"], reason: "Duration too short" }];
  render(<FlowLevelInspector lookups={lookups} document={editorFixture} onChange={vi.fn()} catalog={modelCatalogFixture} issues={problems} />);
  expect(screen.getByRole("tab", { name: "Advanced" })).toHaveAttribute("aria-description", "1 issue");
  expect(screen.getByRole("tab", { name: "Connection" })).toHaveAttribute("aria-description", "1 issue");
  expect(screen.getByText("Choose a handler")).toBeVisible();
  expect(screen.queryByText("Duration too short")).not.toBeInTheDocument();
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Advanced" }), { button: 0 });
  expect(screen.getByText("Duration too short")).toBeInTheDocument();
  expect(screen.queryByText("Choose a handler")).not.toBeInTheDocument();
});

test.each(["tool", "slots"])("Show reveals a tool dialog at its selection: %s", async (field) => {
  const { AgentInspector } = await import("./agent-inspector");
  const { editorFixture } = await import("./editorFixtures");
  const { modelCatalogFixture } = await import("../modelCatalogFixtures");
  const document = structuredClone(editorFixture);
  document.flowDefinition.participants.intake = { type: "agent", prompt: "help", tools: { slots: { type: "mcp", integration: "calendar", tool: "find_slots" } } };
  const problem = { ...issue, path: field === "slots" ? ["participants", "intake", "tools", "slots"] : ["participants", "intake", "tools", "slots", field], reason: "Tool not found" };
  render(<AgentInspector document={document} onChange={vi.fn()} participantKey="intake" tab="tools" catalog={modelCatalogFixture} lookups={{ telephonyServices: [], credentialNames: {}, mcpIntegrations: ["calendar"] }} issues={[problem]} focusRequest={{ id: 1, path: problem.path }} />);
  expect(await screen.findByRole("dialog", { name: "Edit tool" })).toBeInTheDocument();
  expect(screen.getByText("Tool not found")).toBeVisible();
  expect(screen.getByRole("combobox", { name: "Conversation mode" })).toHaveFocus();
});
test("Show focuses hidden variable constraint errors with JSON editing guidance", async () => {
  const { FlowLevelInspector } = await import("./flow-level-inspector");
  const { editorFixture } = await import("./editorFixtures");
  const { modelCatalogFixture } = await import("../modelCatalogFixtures");
  const document = structuredClone(editorFixture);
  document.flowDefinition.call_variables = { sections: { contact: { schema: { type: "object", properties: { name: { type: "string" } } } } } };
  const problem = { ...issue, path: ["call_variables", "sections", "contact", "schema", "properties", "name", "minLength"], reason: "Set a minimum length" };
  render(<FlowLevelInspector lookups={lookups} document={document} onChange={vi.fn()} tab="variables" catalog={modelCatalogFixture} issues={[problem]} focusRequest={{ id: 1, path: problem.path }} />);
  expect(await screen.findByText("Update this constraint in the JSON editor.")).toBeVisible();
  expect(screen.getByText("Set a minimum length").parentElement).toHaveFocus();
  expect(screen.queryByRole("spinbutton")).not.toBeInTheDocument();
});

test("removing an already focused field does not replay its old Show request", () => {
  const request = { id: 1, path: issue.path };
  const { rerender } = render(<Fields request={request} />);
  screen.getByRole("textbox", { name: "Other" }).focus();
  rerender(<Fields request={request} showPrompt={false} />);
  expect(screen.getByRole("textbox", { name: "Other" })).toHaveFocus();
});

test("Show opens the section modal and focuses its constraint when variables are already open", async () => {
  const { FlowLevelInspector } = await import("./flow-level-inspector");
  const { editorFixture } = await import("./editorFixtures");
  const { modelCatalogFixture } = await import("../modelCatalogFixtures");
  const document = structuredClone(editorFixture);
  document.flowDefinition.call_variables = { sections: { contact: { schema: { type: "object", additionalProperties: false, required: ["missing"] } } } };
  const problem = { ...issue, path: ["call_variables", "sections", "contact", "schema", "required"], reason: "Check required fields" };
  const props = { document, onChange: vi.fn(), tab: "variables" as const, catalog: modelCatalogFixture, issues: [problem] };
  const view = render(<FlowLevelInspector lookups={lookups} {...props} />);
  expect(screen.queryByRole("textbox", { name: "contact undeclared required field 1" })).not.toBeInTheDocument();
  view.rerender(<FlowLevelInspector lookups={lookups} {...props} focusRequest={{ id: 1, path: problem.path }} />);
  expect(await screen.findByRole("dialog", { name: "Edit section" })).toBeVisible();
  expect(screen.getByRole("textbox", { name: "contact undeclared required field 1" })).toHaveFocus();
});

test("flow-wide errors stay in the summary instead of blaming an unrelated field", () => {
  const problem = { ...issue, path: [], reason: "Could not validate the flow" };
  render(<Fields issues={[problem]} request={{ id: 1, path: [] }} />);
  expect(screen.getByRole("region", { name: "Other issues in this tab" })).toHaveTextContent(problem.reason);
  expect(screen.getByRole("textbox", { name: "Prompt" })).toHaveAttribute("aria-invalid", "false");
  expect(screen.getByRole("region", { name: "Other issues in this tab" })).toHaveFocus();
});

test("model errors stay off the participant name across inspector tabs", async () => {
  const { AgentInspector } = await import("./agent-inspector");
  const { editorFixture } = await import("./editorFixtures");
  const { modelCatalogFixture } = await import("../modelCatalogFixtures");
  const problem = { ...issue, path: ["participants", "intake", "capabilities", "model_inference", "model"], reason: "The agent reply configuration could not be validated. Review the highlighted settings." };
  const props = { document: editorFixture, onChange: vi.fn(), participantKey: "intake", catalog: modelCatalogFixture, lookups: { telephonyServices: [], credentialNames: {}, mcpIntegrations: [] }, issues: [problem] };
  const view = render(<AgentInspector {...props} tab="prompt" />);
  expect(screen.getByRole("textbox", { name: "Agent name" })).toHaveAttribute("aria-invalid", "false");
  expect(screen.queryByText(problem.reason)).not.toBeInTheDocument();
  expect(screen.getByRole("tab", { name: "Models" })).toHaveAttribute("aria-description", "1 issue");
  view.rerender(<AgentInspector {...props} tab="voice" />);
  expect(screen.getByRole("textbox", { name: "Agent name" })).toHaveAttribute("aria-invalid", "false");
  expect(screen.getAllByText(problem.reason)).toHaveLength(1);
  view.rerender(<AgentInspector {...props} tab="prompt" issues={[{ ...problem, path: ["participants", "intake", "name"], reason: "Choose a unique name" }]} />);
  expect(screen.getByRole("textbox", { name: "Agent name" })).toHaveAccessibleDescription("Choose a unique name");
});

test("Show on a stale mention opens and focuses the agent prompt with one inline message", async () => {
  const { AgentInspector } = await import("./agent-inspector");
  const { editorFixture } = await import("./editorFixtures");
  const { modelCatalogFixture } = await import("../modelCatalogFixtures");
  const { locateIssue } = await import("./errorPresentation");
  const problem = { ...issue, path: ["participants", "intake", "prompt_mentions", "0", "section"], reason: "Choose a readable variable." };
  expect(locateIssue(editorFixture.flowDefinition, problem.path)?.tab).toBe("prompt");
  render(<AgentInspector document={editorFixture} onChange={vi.fn()} participantKey="intake" tab="prompt" catalog={modelCatalogFixture}
    lookups={lookups} issues={[problem]} focusRequest={{ id: 1, path: problem.path }} />);
  const field = screen.getByRole("textbox", { name: "Prompt" });
  expect(field).toHaveFocus();
  expect(field).toHaveAccessibleDescription(/Choose a readable variable/);
  expect(screen.getAllByText(problem.reason)).toHaveLength(1);
});
