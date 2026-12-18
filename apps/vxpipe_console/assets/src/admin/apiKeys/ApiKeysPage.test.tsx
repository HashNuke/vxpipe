import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { ApiKeysPage } from "./ApiKeysPage";
import type { AccessKeysClient, AccessKey } from "./accessKeysApi";
afterEach(cleanup);
const key: AccessKey = { id: "key", name: "Backend", kind: "calls", lastFour: "abcd", createdAt: "2026-10-01T12:00:00Z", tenant: { key: "AAAAAAAAAAAAAAAA", name: "Acme" }, canRevoke: true };
function client(kinds: ("calls" | "full" | "platform")[] = ["calls", "full", "platform"]): AccessKeysClient {
  return { variableGrants: vi.fn(), setVariableGrant: vi.fn(), list: vi.fn().mockResolvedValue({ keys: [key], kinds, page: 1, hasNext: false }),
    tenants: vi.fn().mockResolvedValue({ tenants: [{ key: "BBBBBBBBBBBBBBBB", name: "Remote tenant" }], hasNext: false }),
    create: vi.fn().mockResolvedValue({ key, secret: "one-time-secret" }), revoke: vi.fn().mockResolvedValue(undefined) };
}
test("lists tenant in its own column and remotely selects the tenant for creation", async () => {
  const api = client();
  render(<ApiKeysPage api={api} />);
  expect(await screen.findByRole("columnheader", { name: "Tenant" })).toBeVisible();
  expect(screen.getByRole("cell", { name: "Acme" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Create API key" }));
  expect(screen.getByRole("button", { name: "Create API key" })).toBeDisabled();
  fireEvent.click(screen.getByRole("combobox", { name: "Tenant" }));
  fireEvent.change(screen.getByRole("combobox", { name: "Search tenants" }), { target: { value: "remote" } });
  fireEvent.click(await screen.findByRole("option", { name: "Remote tenant" }));
  expect(api.tenants).toHaveBeenCalledWith("calls", "remote", 1, expect.any(AbortSignal));
  fireEvent.change(screen.getByLabelText("Name"), { target: { value: "Integration" } });
  fireEvent.click(screen.getByRole("button", { name: "Create API key" }));
  await waitFor(() => expect(api.create).toHaveBeenCalledWith("Integration", "calls", "BBBBBBBBBBBBBBBB"));
  expect(await screen.findByDisplayValue("one-time-secret")).toBeVisible();
  expect(screen.getByRole("heading", { name: "API key created for Backend" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Done" }));
  expect(screen.queryByDisplayValue("one-time-secret")).not.toBeInTheDocument();
});
test("platform creation omits tenant and unauthorized types are absent", async () => {
  const api = client(["platform"]);
  render(<ApiKeysPage api={api} initialCreating />);
  const access = await screen.findByRole("combobox", { name: "Access type" });
  expect(within(access).queryByRole("option", { name: "Full Tenant Access" })).not.toBeInTheDocument();
  expect(screen.queryByRole("combobox", { name: "Tenant" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Create API key" }));
  await waitFor(() => expect(api.create).toHaveBeenCalledWith("Application", "platform", null));
});
test("read-only inventory has no creation controls and revoke requires confirmation", async () => {
  const api = client([]);
  render(<ApiKeysPage api={api} />);
  await screen.findByRole("table", { name: "API keys" });
  expect(screen.queryByRole("button", { name: "Create API key" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Revoke Backend" }));
  expect(api.revoke).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole("button", { name: "Confirm revoke" }));
  await waitFor(() => expect(api.revoke).toHaveBeenCalledWith("key"));
});

test("manages only literal fields on one flow, prevents accidental replacement, confirms removal", async () => {
  const api = client();
  const allowed = { ...key, canManageVariables: true };
  vi.mocked(api.list).mockResolvedValue({ keys: [allowed], kinds: ["calls"], page: 1, hasNext: false });
  const flow = "9007199254740993";
  const fields = { customer: ["contact.name", "tier"] };
  api.variableGrants = vi.fn().mockResolvedValue([{ flow, fields }]);
  api.setVariableGrant = vi.fn().mockResolvedValue(undefined);
  render(<ApiKeysPage api={api} />);
  fireEvent.click(await screen.findByRole("button", { name: "Variable access for Backend" }));
  const dialog = within(screen.getByRole("dialog"));
  const add = await dialog.findByRole("button", {name: "Add flow"});
  expect(dialog.getByText(/without notifying the agent/i)).toBeVisible();
  fireEvent.click(add);
  const change = (label: string, value: string) => fireEvent.change(dialog.getByLabelText(label), { target: { value } });
  change("Flow ID", flow);
  change("Section 1", "customer");
  change("Field 1", "phone");
  fireEvent.click(dialog.getByRole("button", { name: "Save access" }));
  expect(dialog.getByRole("alert")).toHaveTextContent("already");
  expect(api.setVariableGrant).not.toHaveBeenCalled();
  fireEvent.click(dialog.getByRole("button", {name: "Cancel"}));
  fireEvent.click(dialog.getByRole("button", { name: "Edit flow " + flow }));
  expect(dialog.getByLabelText("Field 1")).toHaveValue("contact.name");
  fireEvent.click(dialog.getByRole("button", { name: "Remove field 2" }));
  fireEvent.click(dialog.getByRole("button", { name: "Save access" }));
  await waitFor(() => expect(api.setVariableGrant).toHaveBeenCalledWith(key.tenant!.key, key.id, flow, {customer: ["contact.name"]}, expect.any(AbortSignal)));
  fireEvent.click(await dialog.findByRole("button", { name: "Remove flow " + flow }));
  expect(api.setVariableGrant).toHaveBeenCalledTimes(1);
  fireEvent.click(dialog.getByRole("button", {name: "Remove access"}));
  await waitFor(() => expect(api.setVariableGrant).toHaveBeenCalledWith(key.tenant!.key, key.id, flow, {}, expect.any(AbortSignal)));
});

test("revoke permission alone does not expose variable access, even if another key is eligible", async () => {
  const api = client();
  vi.mocked(api.list).mockResolvedValue({ keys: [key, { ...key, id: "platform", name: "Platform", kind: "platform", tenant: null, canManageVariables: true }],
    kinds: ["calls"], page: 1, hasNext: false });
  render(<ApiKeysPage api={api} />);
  expect(await screen.findByRole("button", {name: "Revoke Backend"})).toBeVisible();
  expect(screen.queryByRole("button", { name: /Variable access/ })).toBeNull();
});

test("an unacknowledged save reloads the actual scope before allowing another edit", async () => {
  const api = client();
  vi.mocked(api.list).mockResolvedValue({ keys: [{ ...key, canManageVariables: true }], kinds: ["calls"], page: 1, hasNext: false });
  let names = ["contact.name", "tier"];
  api.variableGrants = vi.fn(async () => [{flow: "42", fields: {customer: names}}]);
  api.setVariableGrant = vi.fn<AccessKeysClient["setVariableGrant"]>(async (_tenant, _id, _flow, fields) => {
    names = fields.customer;
    throw new Error("Unacknowledged after commit");
  });
  render(<ApiKeysPage api={api} />);
  fireEvent.click(await screen.findByRole("button", { name: "Variable access for Backend" }));
  const dialog = within(screen.getByRole("dialog"));
  fireEvent.click(await dialog.findByRole("button", { name: "Edit flow 42" }));
  fireEvent.click(dialog.getByRole("button", { name: "Remove field 2" }));
  fireEvent.click(dialog.getByRole("button", { name: "Save access" }));
  expect(await dialog.findByRole("alert")).toHaveTextContent("Could not confirm");
  expect(dialog.queryByRole("button", { name: "Save access" })).toBeNull();
  fireEvent.click(await dialog.findByRole("button", { name: "Edit flow 42" }));
  expect(api.variableGrants).toHaveBeenCalledTimes(2);
  expect(dialog.queryByLabelText("Field 2")).toBeNull();
  expect(dialog.getByLabelText("Field 1")).toHaveValue("contact.name");
});

test("the variable editor restores its list and focus after a failed load", async () => {
  const api = client();
  vi.mocked(api.list).mockResolvedValue({ keys: [{ ...key, canManageVariables: true }], kinds: ["calls"], page: 1, hasNext: false });
  vi.mocked(api.variableGrants).mockRejectedValueOnce(new Error("unavailable")).mockResolvedValue([]);
  render(<ApiKeysPage api={api} />);
  fireEvent.click(await screen.findByRole("button", { name: "Variable access for Backend" }));
  const dialog = within(screen.getByRole("dialog"));
  fireEvent.click(await dialog.findByRole("button", { name: "Try again" }));
  fireEvent.click(await dialog.findByRole("button", { name: "Add flow" }));
  expect(dialog.getByRole("heading", { name: "Add flow" })).toHaveFocus();
  fireEvent.click(dialog.getByRole("button", { name: "Cancel" }));
  expect(dialog.getByRole("heading", { name: "Variable access" })).toHaveFocus();
  expect(dialog.getByText("This key cannot update any variables yet.")).toBeVisible();
});
