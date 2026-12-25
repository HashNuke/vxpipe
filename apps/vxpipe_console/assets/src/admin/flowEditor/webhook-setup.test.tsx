import { useState } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { createEditorApi, type EditorFetch } from "./editor-api";
import { editorStoryFixture } from "./editorFixtures";
import { agent } from "./edits";
import { AgentToolsPanel } from "./agent-tools-panel";

afterEach(() => { cleanup(); vi.unstubAllGlobals(); });

const base = "/api/tenants/demo/data-destinations";
const url = "https://library.example.com:8792/webhook";
const id = "234f0ee6-f751-46ba-aa0d-9e2eaac5c321";
const current = "whpk_" + "A".repeat(43) + "=";
const info = { version: 1, public_keys: [current] };
const issued = { id, ...info };

async function setup(existing = false, response = () => Response.json(issued, { status: 201 })) {
  const change = vi.fn<EditorFetch>(async () => response());
  const api = createEditorApi("demo", "csrf", async (input, init) => {
    if (!String(input).endsWith("flow-editor-lookups")) return change(input, init);
    return Response.json({
      credential_names: {}, mcp_integrations: [], telephony_services: [],
      tool_catalog: { tools: [], mcp_available: true, destinations: existing ? [{ id, url }] : [] },
    });
  });
  const catalog = (await api.lookups(new AbortController().signal)).toolCatalog;
  const document = structuredClone(editorStoryFixture);
  const intake = agent(document.flowDefinition, "intake");
  intake.variable_permissions = { library_card: ["read"] };
  document.flowDefinition.call_variables = { sections: {
    library_card: { schema: { type: "object", properties: { verified: { type: "boolean" }, status: { type: "string" } } } },
    hidden: { schema: { type: "object", properties: { private: { type: "string" } } } },
  } };
  const onChange = vi.fn();
  function Panel() {
    const [draft, setDraft] = useState(document);
    return <AgentToolsPanel participantKey="intake" document={draft} onChange={next => {
      onChange(next);
      setDraft(next);
    }} integrations={[]} catalog={catalog} />;
  }
  render(<Panel />);
  fireEvent.click(screen.getByRole("button", { name: "Add tool" }));
  fireEvent.click(screen.getByRole("button", { name: "data_request" }));
  const input = screen.getByRole("textbox", { name: /Webhook URL/ });
  expect(input).toHaveAttribute("type", "url");
  expect(input).toBeEnabled();
  expect(screen.queryByRole("combobox", { name: /Webhook URL/ })).toBeNull();
  fireEvent.change(input, { target: { value: url } });
  fireEvent.click(screen.getByRole("combobox", { name: /Success field/ }));
  fireEvent.click(await screen.findByText("library_card.verified"));
  return { input, save: screen.getByRole("button", { name: "Save tool" }), onChange, change };
}

test("saving a new URL closes the editor without issuing credentials", async () => {
  const { save, change, onChange } = await setup();
  expect(screen.queryByText(/hidden|private/)).toBeNull();
  expect(screen.getByText("library_card")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Add field" })).toBeNull();
  expect(change).not.toHaveBeenCalled();
  fireEvent.click(save);
  await waitFor(() => expect(onChange).toHaveBeenCalledOnce());
  expect(screen.queryByRole("dialog")).toBeNull();
  expect(screen.queryByLabelText("Tenant public key")).toBeNull();
  expect(screen.queryByLabelText("Endpoint ID")).toBeNull();
  expect(screen.queryByLabelText("Signing key")).toBeNull();
  expect(screen.queryByLabelText("Callback token")).toBeNull();
  const [target, init] = change.mock.calls[0]!;
  expect(target).toBe(base);
  expect(init?.method).toBe("POST");
  expect(new Headers(init?.headers).get("x-csrf-token")).toBe("csrf");
  expect(JSON.parse(String(init?.body))).toEqual({ url });
  expect(onChange).toHaveBeenCalledTimes(1);
  const flowDefinition = onChange.mock.calls[0]![0].flowDefinition;
  expect(agent(flowDefinition, "intake").tools?.data_request?.settings).toMatchObject({
    url, success_field: { section: "library_card", variable: "verified" },
  });
  expect(JSON.stringify(flowDefinition)).not.toMatch(/whsec_|whpk_|vxak_|"fields"/);
  expect(JSON.stringify(flowDefinition)).not.toContain(id);
});

test("reusing a URL keeps its keys and invalid URLs prevent saving", async () => {
  const { input, save, change, onChange } = await setup(true);
  for (const invalid of ["http://example.com", "https://user@example.com", "https://example.com/#fragment",
    "https://@example.com", "https:///example.com", "https://example.com:0"]) {
    fireEvent.change(input, { target: { value: invalid } });
    expect(save).toBeDisabled();
  }
  fireEvent.change(input, { target: { value: url } });
  fireEvent.click(save);
  expect(onChange).toHaveBeenCalledTimes(1);
  expect(change).not.toHaveBeenCalled();
});

test("a refused webhook setup preserves the draft without saving the tool", async () => {
  const { save, change, onChange, input } = await setup(false, () => new Response(null, {status: 403}));
  fireEvent.click(save);
  await waitFor(() => expect(change).toHaveBeenCalledTimes(1));
  expect(await screen.findByRole("alert")).toHaveTextContent(/permission/i);
  expect(onChange).not.toHaveBeenCalled();
  expect(input).toHaveValue(url);
});

test("an existing webhook has no credential controls and removing the tool only changes the draft", async () => {
  const { save, onChange, change } = await setup(true);
  expect(screen.queryByRole("button", { name: /Manage credentials|Disable webhook|Rotate/ })).toBeNull();
  fireEvent.click(save);
  fireEvent.click(screen.getByRole("button", { name: "Remove data_request" }));
  expect(agent(onChange.mock.lastCall![0].flowDefinition, "intake").tools?.data_request).toBeUndefined();
  expect(change).not.toHaveBeenCalled();
});
