import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { MemoryRouter } from "react-router";
import { afterEach, expect, it, vi } from "vitest";
import { IntegrationsDirectory } from "./IntegrationsDirectory";
import type { IntegrationFetch } from "./useInventory";

afterEach(cleanup);

const base = "/api/tenants/tenant-a/data-destinations";
const destination = { id: "234f0ee6-f751-46ba-aa0d-9e2eaac5c321", url: "https://example.com/crm", fields: { crm_info: ["acquired", "customer.name"] } };
const created = { signing_key: "whsec_synthetic-example", callback_token: "vxd_synthetic-example" };
const inventory = { tenant: { key: "tenant-a", name: "Tenant A" }, installation_version: "0.1.0", directory_status: "local",
  connections: [], mcp_connections: [], page: null, local_items: [], fallback_items: [] };

function mount(handle: IntegrationFetch, canManageDestinations = true) {
  const calls = vi.fn<IntegrationFetch>((url, init) => {
    if (String(url).endsWith("/categories")) return Promise.resolve(Response.json({categories: []}));
    if (String(url).includes("/integrations?")) return Promise.resolve(Response.json(inventory));
    return handle(url, init);
  });
  const app = (actor: string, tenantKey: string | null = "tenant-a", permission = canManageDestinations) =>
    <div className="vx-admin"><MemoryRouter initialEntries={["/t/tenant-a/services"]}>
      <IntegrationsDirectory actorId={actor} tenantKey={tenantKey} csrfToken="test" canManageDestinations={permission} fetchImpl={calls} onManage={vi.fn()} />
    </MemoryRouter></div>;
  const view = render(app("owner"));
  return { calls, update: (actor: string, tenant?: string | null, permission?: boolean) => view.rerender(app(actor, tenant, permission)) };
}

async function open() {
  fireEvent.click(await screen.findByRole("button", { name: "Manage destinations" }));
  return within(await screen.findByRole("dialog"));
}

it("creates a destination with literal fields, shows one-time keys, then clears both on close", async () => {
  let exists = false;
  const { calls } = mount(async (url, init) => {
    if (init?.method === "POST") { exists = true; return Response.json(created, { status: 201 }); }
    return Response.json({ destinations: exists ? [destination] : [] });
  });
  const dialog = await open();
  fireEvent.click(await dialog.findByRole("button", { name: "Add destination" }));
  const change = (label: string, value: string) => fireEvent.change(dialog.getByLabelText(label), { target: { value } });
  change("Webhook URL", "http://example.com/crm");
  change("Section 1", "crm_info");
  change("Field 1", "acquired");
  fireEvent.click(dialog.getByRole("button", { name: "Add field" }));
  change("Section 2", "crm_info");
  change("Field 2", "customer.name");
  fireEvent.click(dialog.getByRole("button", { name: "Create destination" }));
  expect(dialog.getByRole("alert")).toHaveTextContent("HTTPS");
  change("Webhook URL", destination.url);
  fireEvent.click(dialog.getByRole("button", { name: "Create destination" }));
  expect(await dialog.findByLabelText("Signing key")).toHaveValue(created.signing_key);
  expect(dialog.getByLabelText("Signing key").closest(".vx-admin")).not.toBeNull();
  expect(dialog.getByLabelText("Callback token")).toHaveValue(created.callback_token);
  const post = calls.mock.calls.find(([url, init]) => url === base && init?.method === "POST")?.[1];
  expect(new Headers(post?.headers).get("x-csrf-token")).toBe("test");
  expect(JSON.parse(String(post?.body))).toEqual({ url: destination.url, fields: destination.fields });
  fireEvent.click(dialog.getByRole("button", { name: "Done" }));
  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  const next = await open();
  expect(await next.findByText(destination.url)).toBeVisible();
  expect(screen.queryByDisplayValue(created.callback_token)).toBeNull();
  expect(screen.queryByDisplayValue(created.signing_key)).toBeNull();
});

it("requires confirmation for each action and scopes credential display to the current actor", async () => {
  const actions: string[] = [];
  const { update } = mount(async (url, init) => {
    if (url === base) return Response.json({ destinations: [destination] });
    actions.push(init?.method + " " + String(url));
    return String(url).endsWith("/rotate") ? Response.json(created) : new Response(null, {status: 204});
  });
  const dialog = await open();
  fireEvent.click(await dialog.findByRole("button", { name: "Manage" }));
  fireEvent.click(dialog.getByRole("button", { name: "Disable destination" }));
  fireEvent.click(dialog.getByRole("button", { name: "Cancel" }));
  expect(actions).toEqual([]);
  fireEvent.click(dialog.getByRole("button", { name: "Rotate credentials" }));
  expect(dialog.getByText(/stops working immediately/)).toBeVisible();
  fireEvent.click(dialog.getByRole("button", { name: "Confirm rotation" }));
  expect(await dialog.findByLabelText("Callback token")).toHaveValue(created.callback_token);
  expect(actions).toEqual(["POST " + base + "/" + destination.id + "/rotate"]);
  update("other");
  expect(screen.queryByDisplayValue(created.callback_token)).toBeNull();
  expect(screen.queryByRole("dialog")).toBeNull();
  update("other", "tenant-a", false);
  expect(screen.queryByRole("button", {name: "Manage destinations"})).toBeNull();
  update("other", null, true);
  expect(screen.queryByRole("button", {name: "Manage destinations"})).toBeNull();
});

it("does not display raw failure responses and supports a fresh inventory read", async () => {
  let count = 0;
  mount(async () => ++count === 1 ? Response.json({detail: "private-failure"}, {status: 503}) : Response.json({destinations: [destination]}));
  const dialog = await open();
  expect(await dialog.findByRole("alert")).not.toHaveTextContent("private-failure");
  fireEvent.click(dialog.getByRole("button", {name: "Try again"}));
  expect(await dialog.findByText(destination.url)).toBeVisible();
});

it("retires the old key and disables a destination only after confirmation, then refreshes", async () => {
  const calls: string[] = [];
  let live = true;
  mount(async (url, init) => {
    if (url === base) return Response.json({ destinations: live ? [destination] : [] });
    calls.push(init?.method + " " + String(url));
    if (init?.method === "DELETE") live = false;
    return new Response(null, {status: 204});
  });
  const dialog = await open();
  fireEvent.click(await dialog.findByRole("button", {name: "Manage"}));
  expect(dialog.getByText("customer.name")).toBeVisible();
  fireEvent.click(dialog.getByRole("button", {name: "Retire previous key"}));
  expect(calls).toEqual([]);
  fireEvent.click(dialog.getByRole("button", {name: "Confirm retirement"}));
  expect(await dialog.findByText("Previous signing key retired.")).toBeVisible();
  fireEvent.click(await dialog.findByRole("button", {name: "Manage"}));
  fireEvent.click(dialog.getByRole("button", {name: "Disable destination"}));
  expect(calls).toEqual(["POST " + base + "/" + destination.id + "/retire-previous"]);
  fireEvent.click(dialog.getByRole("button", {name: "Confirm disable"}));
  expect(await dialog.findByText("No destinations yet.")).toBeVisible();
  expect(calls.at(-1)).toBe("DELETE " + base + "/" + destination.id);
});

it("cancels a pending rotation when leaving a tenant and protects the new tenant from late results", async () => {
  let signal: AbortSignal | undefined;
  let finish!: (response: Response) => void;
  const { update } = mount(async (url, init) => {
    if (String(url).endsWith("/rotate")) {
      signal = init?.signal ?? undefined;
      return new Promise(resolve => { finish = resolve; });
    }
    return Response.json({ destinations: url === base ? [destination] : [] });
  });
  const dialog = await open();
  fireEvent.click(await dialog.findByRole("button", {name: "Manage"}));
  fireEvent.click(dialog.getByRole("button", {name: "Rotate credentials"}));
  fireEvent.click(dialog.getByRole("button", {name: "Confirm rotation"}));
  expect(dialog.getByRole("button", {name: "Saving…"})).toBeDisabled();
  update("owner", "tenant-b");
  expect(signal?.aborted).toBe(true);
  finish(Response.json(created));
  const next = await open();
  expect(await next.findByText("No destinations yet.")).toBeVisible();
  expect(screen.queryByDisplayValue(created.callback_token)).toBeNull();
});
