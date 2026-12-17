import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { createEditorApi, type EditorFetch } from "./editor-api";
import { editorStoryFixture } from "./editorFixtures";
import { agent } from "./edits";
import { AgentToolsPanel } from "./agent-tools-panel";

afterEach(cleanup);

const base = "/api/tenants/demo/data-destinations";
const url = "https://library.example.com:8792/webhook";
const id = "234f0ee6-f751-46ba-aa0d-9e2eaac5c321";
const issued = { id, signing_key: "whsec_synthetic-example", callback_token: "vxd_synthetic-example" };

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
  const intake = agent(document.source, "intake");
  intake.variable_permissions = { library_card: ["read"] };
  document.source.call_variables = { sections: {
    library_card: { schema: { type: "object", properties: { verified: { type: "boolean" }, status: { type: "string" } } } },
    hidden: { schema: { type: "object", properties: { private: { type: "string" } } } },
  } };
  const onChange = vi.fn();
  const panel = <AgentToolsPanel participantKey="intake" document={document} onChange={onChange} integrations={[]} catalog={catalog} />;
  const view = render(panel);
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
  expect(await screen.findByLabelText("Signing key")).toHaveValue(issued.signing_key);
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
  expect(JSON.stringify(source)).not.toMatch(/whsec_|vxd_|"fields"/);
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

test("a shared URL requires confirmation before rotating credentials", async () => {
  const { change, view } = await setup(true, () => Response.json(issued));
  fireEvent.click(screen.getByRole("button", { name: "Manage credentials" }));
  fireEvent.click(screen.getByRole("button", { name: "Rotate credentials" }));
  expect(change).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole("button", { name: "Confirm rotation" }));
  expect(await screen.findByLabelText("Callback token")).toHaveValue(issued.callback_token);
  expect(change.mock.calls[0]![0]).toBe(base + "/" + id + "/rotate");
  view.unmount();
  expect(screen.queryByDisplayValue(issued.callback_token)).toBeNull();
});

test("retiring a previous signing key keeps the URL active until explicitly disabled", async () => {
  const { change, onChange } = await setup(true, () => new Response(null, { status: 204 }));
  const manage = () => screen.getByRole("button", { name: "Manage credentials" });
  fireEvent.click(manage());
  fireEvent.click(screen.getByRole("button", { name: "Retire previous key" }));
  expect(change).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole("button", { name: "Confirm retirement" }));
  await waitFor(() => expect(manage()).toBeVisible());
  expect(change.mock.calls[0]![0]).toBe(base + "/" + id + "/retire-previous");
  fireEvent.click(manage());
  fireEvent.click(screen.getByRole("button", { name: "Disable webhook" }));
  expect(change).toHaveBeenCalledTimes(1);
  fireEvent.click(screen.getByRole("button", { name: "Confirm disable" }));
  expect(await screen.findByText(/Save the tool to get/)).toBeVisible();
  expect(change.mock.calls[1]![0]).toBe(base + "/" + id);
  expect(change.mock.calls[1]![1]?.method).toBe("DELETE");
  expect(onChange).not.toHaveBeenCalled();
});
