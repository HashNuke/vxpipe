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
test("a data request saves explicit export approval and its literal field into the agent", async () => {
  const document = structuredClone(editorStoryFixture);
  const intake = agent(document.source, "intake");
  intake.variable_permissions = { crm: ["read"] };
  document.source.call_variables = { sections: {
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
  expect(save).toBeDisabled();
  fireEvent.click(screen.getByRole("checkbox", { name: /Approve/ }));
  fireEvent.click(save);
  const next = onChange.mock.calls[0]![0];
  expect(agent(next.source,"intake").tools?.data_request).toMatchObject({
    type: "platform", tool: "data_request", conversation_mode: "non_blocking",
    settings: { url, success_field: { section: "crm", variable: "lookup.found" }, timeout_seconds: 120, retry_limit: 1, export_approved: true },
  });
  expect(validateSource(next.source).filter(issue => issue.path.includes("data_request"))).toEqual([]);
  const expanded = structuredClone(next.source);
  expanded.call_variables.sections.crm.schema.properties.extra = { type: "string" };
  expect(() => applyJson(next, JSON.stringify(expanded))).toThrow(/approval/);
  const redirected = structuredClone(next.source.participants.intake);
  redirected.tools.data_request.settings.url = "https://example.com/other";
  expect(() => applyJson(next, JSON.stringify(redirected), "intake")).toThrow(/approval/);
  for (const changed of [setSectionPermission(next, "intake", "hidden", ["read"]), setVariableField(next, "crm", "extra", { type: "string" }, false)]) {
    expect(agent(changed.source,"intake").tools?.data_request?.settings?.export_approved).toBe(false);
  }
});

test("removed actions must be cleared and only eligible literal flags can be chosen", () => {
  const document = structuredClone(editorStoryFixture);
  const intake = agent(document.source, "intake");
  intake.variable_permissions = { crm: ["read"] };
  document.source.call_variables = { sections: { crm: { schema: { type: "object", properties: {
    found: { type: "boolean" }, nonnull: { type: "boolean", nullable: false }, restricted: { type: "boolean", enum: [true] }, taken: { type: "boolean" },
  } } } } };
  const settings = { url, success_field: { section: "crm", variable: "found" }, timeout_seconds: 120, retry_limit: 1, export_approved: true,
    protected_tools: ["removed"], evidence_sections: [], protected_transfers: [] };
  intake.tools = { data_request: { type: "platform", tool: "data_request", settings } };
  document.source.participants.other = { ...intake, tools: { data_request: { type: "platform", tool: "data_request", settings: {
    ...settings, success_field: { section: "crm", variable: "taken" },
  } } } };
  const catalog = catalogWithWebhook();
  render(<AgentToolsPanel participantKey="intake" document={document} onChange={vi.fn()} integrations={[]} catalog={catalog} />);
  fireEvent.click(screen.getByRole("button", { name: "Edit data_request" }));
  expect(screen.getByRole("button", { name: "Save tool" })).toBeDisabled();
  fireEvent.click(screen.getByText("Protected actions"));
  fireEvent.click(screen.getByRole("checkbox", { name: /removed/ }));
  expect(screen.getByRole("button", { name: "Save tool" })).toBeEnabled();
  fireEvent.click(screen.getByRole("combobox", { name: /Success field/ }));
  expect(screen.queryAllByRole("option", { name: /^crm\./ })).toHaveLength(1);
});

test("the generic picker never adds data_request without settings", () => {
  const catalog = { tools: [{ type: "platform" as const, tool: "data_request", description: "Request" }], mcpAvailable: true };
  render(<AgentToolsPanel participantKey="intake" document={editorStoryFixture} onChange={vi.fn()} integrations={[]} catalog={catalog} />);
  fireEvent.click(screen.getByRole("button", { name: "Add tool" }));
  expect(screen.queryByRole("button", { name: "data_request" })).toBeNull();
});
