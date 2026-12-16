import { expect, test, vi } from "vitest";
import { AccessKeysApi } from "./accessKeysApi";

test("key administration uses canonical session routes with scoped filters and CSRF writes", async () => {
  const key = { id: "key-id", name: "Backend", kind: "calls", last_four: "abcd", tenant: { key: "TENANT", name: "Acme" }, created_at: "2026-10-15T00:00:00Z", can_revoke: true };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json({ keys: [key], creatable_kinds: ["calls"], pagination: { page: 2, has_next: false } }))
    .mockResolvedValueOnce(Response.json({ tenants: [key.tenant], pagination: { has_next: false } }))
    .mockResolvedValueOnce(Response.json({ key, secret: "synthetic-once" }, { status: 201 }))
    .mockResolvedValueOnce(new Response(null, { status: 204 }));
  const api = new AccessKeysApi("synthetic-csrf", fetcher);
  const signal = new AbortController().signal;
  expect((await api.list("100% & _", 2, signal)).keys[0].lastFour).toBe("abcd");
  await api.tenants("calls", "Acme", 1, signal);
  expect((await api.create("Backend", "calls", "TENANT")).secret).toBe("synthetic-once");
  await api.revoke("key/id");
  expect(fetcher.mock.calls.map(([url]) => url)).toEqual([
    "/api/api-keys?q=100%25+%26+_&page=2", "/api/api-keys/tenants?kind=calls&q=Acme&page=1",
    "/api/api-keys", "/api/api-keys/key%2Fid",
  ]);
  expect(fetcher.mock.calls[0][1]).toMatchObject({ signal, credentials: "same-origin", cache: "no-store" });
  expect(fetcher.mock.calls[2][1]).toMatchObject({ method: "POST", credentials: "same-origin",
    headers: { "x-csrf-token": "synthetic-csrf" }, body: JSON.stringify({ name: "Backend", kind: "calls", tenant_key: "TENANT" }) });
  expect(fetcher.mock.calls[3][1]).toMatchObject({ method: "DELETE", headers: { "x-csrf-token": "synthetic-csrf" } });
});

test("tenant field permissions use the public key ID, exact flow ID and a CSRF-protected replacement", async () => {
  const tenant = "AAAAAAAAAAAAAAAA";
  const key = { id: "304aeeac-e30a-4206-89fd-c8ec088194be", name: "Backend", kind: "calls", last_four: "abcd",
    tenant: { key: tenant, name: "Acme" }, created_at: "2026-10-15T00:00:00Z", can_revoke: true, can_manage_variables: true };
  const flow = "9007199254740993";
  const fields = { crm_info: ["customer.name"] };
  const base = "/api/tenants/" + tenant + "/api-keys/" + key.id + "/variable-grants";
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json({ keys: [key], creatable_kinds: ["calls"], pagination: { page: 1, has_next: false } }))
    .mockResolvedValueOnce(Response.json({ grants: [{ flow_id: flow, fields }] }))
    .mockResolvedValueOnce(new Response(null, {status: 204}))
    .mockResolvedValueOnce(Response.json({ grants: [{ flow_id: flow, fields: { crm_info: [1] } }] }));
  const api = new AccessKeysApi("test", fetcher);
  const signal = new AbortController().signal;
  expect((await api.list("", 1)).keys[0].canManageVariables).toBe(true);
  expect(await api.variableGrants(tenant, key.id, signal)).toEqual([{ flow, fields }]);
  await api.setVariableGrant(tenant, key.id, flow, fields, signal);
  expect(fetcher.mock.calls[1][0]).toBe(base);
  expect(fetcher.mock.calls[2][0]).toBe(base + "/" + flow);
  expect(fetcher.mock.calls[2][1]).toMatchObject({ method: "PUT", headers: { "x-csrf-token": "test" }, signal, body: JSON.stringify({fields}) });
  await expect(api.variableGrants(tenant, key.id, signal)).rejects.toThrow();
});
