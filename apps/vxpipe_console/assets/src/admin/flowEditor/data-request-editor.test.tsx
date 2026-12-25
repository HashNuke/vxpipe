import { IssueScope } from "./issue-scope";
import { applyJson } from "./json-edits";
import { setSectionPermission, setVariableField } from "./variables";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { AgentToolsPanel } from "./agent-tools-panel";
import { editorStoryFixture } from "./editorFixtures";
import { agent } from "./edits";
import { validateSource } from "./validation";
import { createWebhookClient } from "./webhook-client";

afterEach(cleanup);
const url = "https://example.com/crm";
function catalogWithWebhook() {
  const webhooks = createWebhookClient("demo", "fixture", vi.fn(), [{ url, id: "234f0ee6-f751-46ba-aa0d-9e2eaac5c321" }]);
  return { tools: [], mcpAvailable: true, webhooks };
}
test("a data request lists readable sections and saves the success field without approval", async () => {
  const document = structuredClone(editorStoryFixture);
  const intake = agent(document.flowDefinition, "intake");
  intake.variable_permissions = { crm: ["read"] };
  document.flowDefinition.call_variables = { sections: {
    crm: { schema: { type: "object", properties: { "lookup.found": { type: "boolean" }, id: { type: "string" } } } },
    hidden: { schema: { type: "object", properties: { found: { type: "boolean" } } } },
  } };
  const onChange = vi.fn();
  const catalog = catalogWithWebhook();
  render(<AgentToolsPanel participantKey="intake" document={document} onChange={onChange} integrations={[]} catalog={catalog} />);
  fireEvent.click(screen.getByRole("button", { name: "Add tool" }));
  fireEvent.click(screen.getByRole("button", { name: "data_request" }));
  fireEvent.change(screen.getByLabelText(/Webhook URL/), { target: { value: url } });
  fireEvent.click(screen.getByRole("combobox", { name: /Success field/ }));
  fireEvent.change(screen.getByLabelText("Search boolean variables"), { target: { value: "found" } });
  expect(screen.queryByText("hidden.found")).toBeNull();
  fireEvent.click(await screen.findByText("crm.lookup.found"));
  const save = screen.getByRole("button", { name: "Save tool" });
  expect(save).toBeEnabled();
  expect(screen.queryByText(/Approve sharing|Identity evidence|can update fields/)).toBeNull();
  expect(screen.getByText("crm")).toBeVisible();
  expect(screen.queryByText(/lookup.found, id|hidden/)).toBeNull();
  fireEvent.click(save);
  const next = onChange.mock.calls[0]![0];
  expect(agent(next.flowDefinition,"intake").tools?.data_request).toMatchObject({
    type: "platform", tool: "data_request", conversation_mode: "non_blocking",
    settings: { url, success_field: { section: "crm", variable: "lookup.found" }, timeout_seconds: 120, retry_limit: 1, retry_mode: "automatic" },
  });
  expect(next.flowDefinition.participants.intake.tools.data_request.settings).not.toHaveProperty("export_approved");
  expect(next.flowDefinition.participants.intake.tools.data_request.settings).not.toHaveProperty("evidence_sections");
  expect(validateSource(next.flowDefinition).filter(issue => issue.path.includes("data_request"))).toEqual([]);
  const invalid = structuredClone(next.flowDefinition);
  invalid.participants.intake.tools.data_request.settings.retry_mode = "forever";
  expect(validateSource(invalid).some(issue => issue.path.at(-1) === "retry_mode")).toBe(true);
  const expanded = structuredClone(next.flowDefinition);
  expanded.call_variables.sections.crm.schema.properties.extra = { type: "string" };
  expect(() => applyJson(next, JSON.stringify(expanded))).not.toThrow();
  const redirected = structuredClone(next.flowDefinition.participants.intake);
  redirected.tools.data_request.settings.url = "https://example.com/other";
  expect(() => applyJson(next, JSON.stringify(redirected), "intake")).not.toThrow();
  for (const changed of [setSectionPermission(next, "intake", "hidden", ["read"]), setVariableField(next, "crm", "extra", { type: "string" }, false)]) {
    expect(validateSource(changed.flowDefinition).filter(issue => issue.path.includes("data_request"))).toEqual([]);
  }
});

test("only transfers are selectable and older restrictions survive edits", () => {
  const document = structuredClone(editorStoryFixture);
  const intake = agent(document.flowDefinition, "intake");
  intake.variable_permissions = { crm: ["read"] };
  document.flowDefinition.call_variables = { sections: { crm: { schema: { type: "object", properties: {
    found: { type: "boolean" }, nonnull: { type: "boolean", nullable: false }, restricted: { type: "boolean", enum: [true] }, taken: { type: "boolean" },
  } } } } };
  intake.transfers = ["other"];
  const settings = { url, success_field: { section: "crm", variable: "found" }, timeout_seconds: 120, retry_limit: 1, export_approved: true,
    protected_tools: ["hangup"], evidence_sections: ["crm"], protected_transfers: ["removed"] };
  intake.tools = { hangup: { type: "platform", tool: "hangup" }, data_request: { type: "platform", tool: "data_request", settings } };
  document.flowDefinition.participants.other = { ...intake, name: "Library front desk", tools: { data_request: { type: "platform", tool: "data_request", settings: {
    ...settings, success_field: { section: "crm", variable: "taken" },
  } } } };
  const catalog = catalogWithWebhook();
  const onChange = vi.fn();
  render(<AgentToolsPanel participantKey="intake" document={document} onChange={onChange} integrations={[]} catalog={catalog} />);
  fireEvent.click(screen.getByRole("button", { name: "Edit data_request" }));
  expect(screen.getByRole("checkbox", { name: /Retry automatically/ })).not.toBeChecked();
  expect(screen.getByRole("button", { name: "Save tool" })).toBeDisabled();
  expect(screen.queryByText(/Protected actions|Identity evidence|Require success before use/)).toBeNull();
  expect(screen.getByText("Require success before transfer")).toBeVisible();
  expect(screen.getByText(/Only transfers from this agent/)).toBeVisible();
  fireEvent.click(screen.getByRole("checkbox", { name: "Library front desk" }));
  fireEvent.click(screen.getByRole("checkbox", { name: /removed/ }));
  expect(screen.getByRole("button", { name: "Save tool" })).toBeEnabled();
  fireEvent.click(screen.getByRole("combobox", { name: /Success field/ }));
  expect(screen.queryAllByRole("option", { name: /^crm\./ })).toHaveLength(1);
  fireEvent.click(screen.getByRole("option", { name: "crm.found" }));
  fireEvent.click(screen.getByRole("button", { name: "Save tool" }));
  expect(agent(onChange.mock.calls[0]![0].flowDefinition, "intake").tools?.data_request?.settings).toMatchObject({
    protected_transfers: ["other"], evidence_sections: ["crm"], protected_tools: ["hangup"],
  });
  expect(agent(onChange.mock.calls[0]![0].flowDefinition, "intake").tools?.data_request?.settings).not.toHaveProperty("retry_mode");
});

test("an existing lookup can opt into automatic retries and switch back to agent choice", () => {
  const document = structuredClone(editorStoryFixture);
  const intake = agent(document.flowDefinition, "intake");
  intake.variable_permissions = { crm: ["read"] };
  document.flowDefinition.call_variables = { sections: { crm: { schema: { type: "object", properties: {
    found: { type: "boolean" },
  } } } } };
  intake.tools = { data_request: { type: "platform", tool: "data_request", settings: {
    url, success_field: { section: "crm", variable: "found" }, timeout_seconds: 12, retry_limit: 2, protected_transfers: [],
  } } };
  const onChange = vi.fn();
  const props = { participantKey: "intake", document, onChange, integrations: [], catalog: catalogWithWebhook() };
  const { rerender } = render(<AgentToolsPanel {...props} />);
  for (const [index, automatic] of [true, false].entries()) {
    fireEvent.click(screen.getByRole("button", { name: "Edit data_request" }));
    const option = screen.getByRole("checkbox", { name: /Retry automatically/ });
    expect((option as HTMLInputElement).checked).toBe(!automatic);
    fireEvent.click(option);
    fireEvent.click(screen.getByRole("button", { name: "Save tool" }));
    const next = onChange.mock.calls[index]![0];
    const saved = agent(next.flowDefinition, "intake").tools!.data_request!.settings!;
    expect(saved.retry_mode ?? "agent").toBe(automatic ? "automatic" : "agent");
    expect(saved.retry_limit).toBe(2);
    rerender(<AgentToolsPanel {...props} document={next} />);
  }
});

test("the generic picker never adds data_request without settings", () => {
  const catalog = { tools: [{ type: "platform" as const, tool: "data_request", description: "Request" }], mcpAvailable: true };
  render(<AgentToolsPanel participantKey="intake" document={editorStoryFixture} onChange={vi.fn()} integrations={[]} catalog={catalog} />);
  fireEvent.click(screen.getByRole("button", { name: "Add tool" }));
  expect(screen.queryByRole("button", { name: "data_request" })).toBeNull();
});

test("an older data request explains how to recover inside its own tool row", async () => {
  const document = structuredClone(editorStoryFixture);
  const intake = agent(document.flowDefinition, "intake");
  intake.variable_permissions = { crm: ["read"] };
  document.flowDefinition.call_variables = { sections: { crm: { schema: { type: "object", properties: { found: { type: "boolean" } } } } } };
  intake.tools = { ...intake.tools, data_request: { type: "platform", tool: "data_request", settings: {
    url, success_field: { section: "crm", variable: "found" }, timeout_seconds: 120, retry_limit: 1,
    protected_transfers: [], export_approved: false,
  } } };
  const issues = validateSource(document.flowDefinition).filter(issue => issue.path.includes("export_approved"));
  render(<IssueScope issues={issues}><AgentToolsPanel participantKey="intake" document={document}
    onChange={vi.fn()} integrations={[]} catalog={catalogWithWebhook()} /></IssueScope>);
  const alert = await screen.findByRole("alert");
  expect(alert).toHaveTextContent("Review the shared sections, then select “Save tool”.");
  expect(screen.getByText("crm.found").closest('[data-slot="item"]')).toContainElement(alert);
  expect(screen.getByText("platform · transfer").closest('[data-slot="item"]')).not.toContainElement(alert);
});
