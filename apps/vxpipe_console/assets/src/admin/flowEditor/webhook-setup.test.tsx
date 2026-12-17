import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { createEditorApi, type EditorFetch } from "./editor-api";
import { editorStoryFixture } from "./editorFixtures";
import { agent } from "./edits";
import { AgentToolsPanel } from "./agent-tools-panel";
import { FlowEditorLayout } from "./flow-editor-layout";

vi.mock("./flow-canvas", () => ({ FlowCanvas: () => null }));
afterEach(() => { cleanup(); vi.unstubAllGlobals(); });

const base = "/api/tenants/demo/data-destinations";
const url = "https://library.example.com:8792/webhook";
const id = "234f0ee6-f751-46ba-aa0d-9e2eaac5c321";
const signing = "/api/tenants/demo/webhook-signing-keys";
const current = "whpk_" + "A".repeat(43) + "=";
const fresh = "whpk_" + "B".repeat(42) + "A=";
const info = { version: 1, public_keys: [current] };
const issued = { id, ...info, callback_token: "vxd_synthetic-example" };

async function setup(existing = false, response = () => Response.json(issued, { status: 201 }), responsive = false) {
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
  const intake = agent(document.source, "intake");
  intake.variable_permissions = { library_card: ["read"] };
  document.source.call_variables = { sections: {
    library_card: { schema: { type: "object", properties: { verified: { type: "boolean" }, status: { type: "string" } } } },
    hidden: { schema: { type: "object", properties: { private: { type: "string" } } } },
  } };
  const onChange = vi.fn();
  const panel = <AgentToolsPanel participantKey="intake" document={document} onChange={onChange} integrations={[]} catalog={catalog} />;
  const view = render(responsive ? <FlowEditorLayout document={document} backHref="/flows" onEditFlowName={vi.fn()} onSaveDraft={vi.fn()} onPublish={vi.fn()} onShowIssues={vi.fn()}
    onAddNode={vi.fn()} onConnect={vi.fn()} onSelectNode={vi.fn()} onSelectEdge={vi.fn()} selectedNodeId="intake"
    inspector={panel} inspectorTitle="Intake" /> : panel);
  fireEvent.click(screen.getByRole("button", { name: "Add tool" }));
  fireEvent.click(screen.getByRole("button", { name: "data_request" }));
  const input = screen.getByRole("textbox", { name: /Webhook URL/ });
  expect(input).toHaveAttribute("type", "url");
  expect(input).toBeEnabled();
  expect(screen.queryByRole("combobox", { name: /Webhook URL/ })).toBeNull();
  fireEvent.change(input, { target: { value: url } });
  fireEvent.click(screen.getByRole("combobox", { name: /Success field/ }));
  fireEvent.click(await screen.findByText("library_card.verified"));
  const approval = screen.getByRole("checkbox", { name: /Approve/ });
  fireEvent.click(approval);
  return { input, approval, save: screen.getByRole("button", { name: "Save tool" }), onChange, change, view };
}

test("a new HTTPS webhook is configured in the tool without a list of writable fields", async () => {
  const { save, change, onChange } = await setup();
  expect(screen.queryByText(/hidden|private/)).toBeNull();
  expect(screen.getByText(/verified, status/)).toBeVisible();
  expect(screen.queryByRole("button", { name: "Add field" })).toBeNull();
  expect(change).not.toHaveBeenCalled();
  fireEvent.click(save);
  expect(await screen.findByLabelText("Tenant public key")).toHaveValue(current);
  expect(screen.getByLabelText("Endpoint ID")).toHaveValue(id);
  expect(screen.queryByLabelText("Signing key")).toBeNull();
  expect(screen.getByLabelText("Callback token")).toHaveAttribute("type", "password");
  expect(screen.getByText(/only see this token once/i)).toBeVisible();
  expect(screen.getByLabelText("Callback token")).toHaveValue(issued.callback_token);
  const [target, init] = change.mock.calls[0]!;
  expect(target).toBe(base);
  expect(init?.method).toBe("POST");
  expect(new Headers(init?.headers).get("x-csrf-token")).toBe("csrf");
  expect(JSON.parse(String(init?.body))).toEqual({ url });
  fireEvent.click(screen.getByRole("button", { name: "Done" }));
  expect(screen.queryByDisplayValue(issued.callback_token)).toBeNull();
  expect(onChange).toHaveBeenCalledTimes(1);
  const source = onChange.mock.calls[0]![0].source;
  expect(agent(source, "intake").tools?.data_request?.settings).toMatchObject({
    url, success_field: { section: "library_card", variable: "verified" }, export_approved: true,
  });
  expect(JSON.stringify(source)).not.toMatch(/whsec_|whpk_|vxd_|"fields"/);
  expect(JSON.stringify(source)).not.toContain(id);
});

test("reusing a URL keeps its keys and editing it requires fresh approval", async () => {
  const { input, approval, save, change, onChange } = await setup(true);
  for (const invalid of ["http://example.com", "https://user@example.com", "https://example.com/#fragment",
    "https://@example.com", "https:///example.com", "https://example.com:0"]) {
    fireEvent.change(input, { target: { value: invalid } });
    expect(approval).not.toBeChecked();
    fireEvent.click(approval);
    expect(save).toBeDisabled();
  }
  fireEvent.change(input, { target: { value: url } });
  fireEvent.click(approval);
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

test("managing an existing URL reads public information and rotates only its callback token", async () => {
  const { change, view } = await setup(true);
  change.mockResolvedValueOnce(Response.json(info)).mockResolvedValueOnce(Response.json(issued));
  fireEvent.click(screen.getByRole("button", { name: "Manage credentials" }));
  expect(await screen.findByLabelText("Endpoint ID")).toHaveValue(id);
  expect(screen.getByLabelText("Tenant public key")).toHaveValue(current);
  expect(screen.queryByLabelText("Callback token")).toBeNull();
  expect(screen.queryByRole("button", { name: "Retire previous key" })).toBeNull();
  expect(change.mock.calls[0]![0]).toBe(signing);
  expect(change.mock.calls[0]![1]?.method).toBe("GET");
  expect(change.mock.calls[0]![1]?.body).toBeUndefined();
  fireEvent.click(screen.getByRole("button", { name: "Rotate callback token" }));
  expect(change).toHaveBeenCalledTimes(1);
  fireEvent.click(screen.getByRole("button", { name: "Confirm rotation" }));
  expect(await screen.findByLabelText("Callback token")).toHaveValue(issued.callback_token);
  expect(change.mock.calls[1]![0]).toBe(base + "/" + id + "/rotate");
  expect(JSON.parse(String(change.mock.calls[1]![1]?.body))).toEqual({});
  view.unmount();
  expect(screen.queryByDisplayValue(issued.callback_token)).toBeNull();
});

test("tenant-wide signing rotation preserves URL tokens and requires confirmation before retirement", async () => {
  const { change, onChange } = await setup(true);
  change.mockResolvedValueOnce(Response.json(info))
    .mockResolvedValueOnce(Response.json({ version: 2, public_keys: [fresh, current] }))
    .mockResolvedValueOnce(Response.json({ version: 3, public_keys: [fresh] }))
    .mockResolvedValueOnce(new Response(null, { status: 204 }));
  fireEvent.click(screen.getByRole("button", { name: "Manage credentials" }));
  fireEvent.click(await screen.findByRole("button", { name: "Rotate tenant signing key" }));
  expect(screen.getByText(/every webhook in this tenant/i)).toBeVisible();
  expect(change).toHaveBeenCalledTimes(1);
  fireEvent.click(screen.getByRole("button", { name: "Confirm rotation" }));
  expect(await screen.findByLabelText("Previous public key")).toHaveValue(current);
  expect(screen.getByLabelText("Tenant public key")).toHaveValue(fresh);
  expect(screen.queryByLabelText("Callback token")).toBeNull();
  expect(screen.queryByRole("button", { name: "Rotate tenant signing key" })).toBeNull();
  expect(change.mock.calls[1]![0]).toBe(signing + "/rotate");
  expect(change.mock.calls[1]![1]?.method).toBe("POST");
  expect(JSON.parse(String(change.mock.calls[1]![1]?.body))).toEqual({ version: 1 });
  fireEvent.click(screen.getByRole("button", { name: "Retire previous key" }));
  expect(change).toHaveBeenCalledTimes(2);
  fireEvent.click(screen.getByRole("button", { name: "Confirm retirement" }));
  expect(await screen.findByLabelText("Tenant public key")).toHaveValue(fresh);
  expect(screen.queryByLabelText("Previous public key")).toBeNull();
  expect(change.mock.calls[2]![0]).toBe(signing + "/retire-previous");
  expect(JSON.parse(String(change.mock.calls[2]![1]?.body))).toEqual({ version: 2 });
  fireEvent.click(screen.getByRole("button", { name: "Disable webhook" }));
  expect(change).toHaveBeenCalledTimes(3);
  fireEvent.click(screen.getByRole("button", { name: "Confirm disable" }));
  expect(await screen.findByText(/Save the tool to get/)).toBeVisible();
  expect(change.mock.calls[3]![0]).toBe(base + "/" + id);
  expect(change.mock.calls[3]![1]?.method).toBe("DELETE");
  expect(onChange).not.toHaveBeenCalled();
});

test("a stale tenant version cannot silently retire a different key", async () => {
  const { change, onChange } = await setup(true);
  change.mockResolvedValueOnce(Response.json({ version: 2, public_keys: [fresh, current] }))
    .mockResolvedValueOnce(new Response(null, { status: 409 }));
  fireEvent.click(screen.getByRole("button", { name: "Manage credentials" }));
  fireEvent.click(await screen.findByRole("button", { name: "Retire previous key" }));
  fireEvent.click(screen.getByRole("button", { name: "Confirm retirement" }));
  expect(await screen.findByRole("alert")).toHaveTextContent(/reload/i);
  expect(onChange).not.toHaveBeenCalled();
});

test("legacy signing secrets are never displayed as public keys", async () => {
  const { save, onChange } = await setup(false, () => Response.json({
    ...issued, public_keys: ["whsec_invalid"],
  }, { status: 201 }));
  fireEvent.click(save);
  expect(await screen.findByRole("alert")).toBeVisible();
  expect(screen.queryByDisplayValue("whsec_invalid")).toBeNull();
  expect(onChange).not.toHaveBeenCalled();
});

test("switching to a phone viewport cannot discard the one-time token before Done", async () => {
  vi.stubGlobal("innerWidth", 1280);
  const { save, onChange } = await setup(false, undefined, true);
  fireEvent.click(save);
  await screen.findByLabelText("Callback token");
  vi.stubGlobal("innerWidth", 390);
  fireEvent(window, new Event("resize"));
  expect(screen.getByLabelText("Callback token")).toHaveValue(issued.callback_token);
  fireEvent.click(screen.getByRole("button", { name: "Done" }));
  expect(onChange).toHaveBeenCalledOnce();
  expect(screen.queryByLabelText("Callback token")).toBeNull();
  expect(document.querySelector("[data-flow-editor-sidebar]")).toBeNull();
});
