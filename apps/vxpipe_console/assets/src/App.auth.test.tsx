import {
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
} from "@testing-library/react";
import { afterEach, expect, test, vi, type Mock } from "vitest";

import { App } from "./test/ResourceApp";

afterEach(() => {
  cleanup();
  window.history.replaceState({}, "", "/admin");
});

const response = (body: unknown, status = 200) =>
  Promise.resolve(new Response(JSON.stringify(body), { status }));

const noContent = () => Promise.resolve(new Response(null, { status: 204 }));

test("production setup submits the normalized installation URL with the first account", async () => {
  window.history.replaceState({}, "", "/auth/setup");
  const fetchImpl = vi.fn((input: RequestInfo | URL) => String(input) === "/auth/api/status" ? response({ status: "pending_first_run" }) : response({ ok: true }));
  const authenticated = vi.fn();
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} onAuthenticated={authenticated} />);
  fireEvent.change(await screen.findByLabelText("Installation URL"), { target: { value: "https://calls.example.test:8443/setup" } });
  fireEvent.click(screen.getByRole("button", { name: /Continue/ }));
  fireEvent.change(screen.getByLabelText("Email"), { target: { value: "owner@example.test" } });
  fireEvent.change(screen.getByLabelText("Password"), { target: { value: "example long password" } });
  fireEvent.change(screen.getByLabelText("Confirm password"), { target: { value: "example long password" } });
  fireEvent.click(screen.getByRole("button", { name: /Create Superadmin/ }));
  await waitFor(() => expect(authenticated).toHaveBeenCalledOnce());
  expect(fetchImpl).toHaveBeenCalledWith("/auth/api/setup", expect.objectContaining({ body: JSON.stringify({ email: "owner@example.test", password: "example long password", password_confirmation: "example long password", public_url: "https://calls.example.test:8443" }) }));
});

test("production Installation settings load and save through the session API with a revision", async () => {
  window.history.replaceState({}, "", "/platform/installation");
  const base = sessionFetch();
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input) === "/api/installation") return response(init?.method === "PATCH" ? { public_url: "https://new.example.test", revision: 3 } : { public_url: "https://old.example.test", revision: 2 });
    return base(input, init);
  });
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);
  const input = await screen.findByLabelText("Vxpipe URL");
  await waitFor(() => expect(input).toHaveValue("https://old.example.test"));
  fireEvent.change(input, { target: { value: "https://new.example.test/admin" } });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  fireEvent.click(screen.getByRole("button", { name: "Change URL" }));
  await waitFor(() => expect(screen.getByRole("status")).toHaveTextContent("Vxpipe URL updated"));
  expect(fetchImpl).toHaveBeenCalledWith("/api/installation", expect.objectContaining({ method: "PATCH", headers: expect.objectContaining({ "x-csrf-token": "csrf-token" }), body: JSON.stringify({ public_url: "https://new.example.test", revision: 2 }) }));
});

test("an admin saves Diagnostics with a revision without fetching URL settings", async () => {
  window.history.replaceState({}, "", "/platform/installation");
  const base = sessionFetch(adminRole);
  let saved = { enabled: false, morse_provider_enabled: false, revision: 2 };
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input) === "/api/installation/diagnostics") {
      if (init?.method === "PATCH") saved = { enabled: true, morse_provider_enabled: true, revision: 3 };
      return response(saved);
    }
    return base(input, init);
  });
  const mounted = render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);
  const toggle = await screen.findByRole("checkbox", { name: "Benchmark using Silero VAD" });
  expect(toggle).not.toBeChecked();
  expect(screen.queryByLabelText("Vxpipe URL")).not.toBeInTheDocument();
  fireEvent.click(toggle);
  fireEvent.click(screen.getByRole("checkbox", { name: "Enable MorseCode provider" }));
  expect(fetchImpl.mock.calls.some(([, init]) => init?.method === "PATCH")).toBe(false);
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  await screen.findByText("Diagnostics setting saved.");
  expect(fetchImpl).toHaveBeenCalledWith("/api/installation/diagnostics", expect.objectContaining({ method: "PATCH", headers: expect.objectContaining({ "x-csrf-token": "csrf-token" }), body: JSON.stringify({ enabled: true, morse_provider_enabled: true, revision: 2 }) }));
  expect(fetchImpl.mock.calls.some(([path]) => path === "/api/installation")).toBe(false);
  mounted.unmount();
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);
  expect(await screen.findByRole("checkbox", { name: "Benchmark using Silero VAD" })).toBeChecked();
});

test("local Superadmin recovery signs in after a valid proof", async () => {
  window.history.replaceState({}, "", "/auth/recover");
  const fetchImpl = vi.fn((input: RequestInfo | URL) => {
    const path = String(input);
    if (path === "/auth/api/status") return response({ status: "complete" });
    if (path === "/auth/api/recover") return response({ ok: true });
    return response({}, 404);
  });

  const authenticated = vi.fn();
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} onAuthenticated={authenticated} />);
  expect(await screen.findByRole("heading", { name: "Recover Superadmin access" })).toBeVisible();
  fireEvent.change(screen.getByLabelText("Email"), { target: { value: "owner@example.test" } });
  fireEvent.change(screen.getByLabelText("Password"), { target: { value: "replacement passphrase" } });
  fireEvent.change(screen.getByLabelText("Confirm password"), { target: { value: "replacement passphrase" } });
  fireEvent.change(screen.getByLabelText("Recovery token"), { target: { value: "local-proof" } });
  fireEvent.click(screen.getByRole("button", { name: /Recover access/ }));

  await waitFor(() => expect(authenticated).toHaveBeenCalledOnce());
  // A full document load obtains the new session CSRF token before any writes.
  expect(window.location.pathname).toBe("/auth/recover");
  expect(fetchImpl).toHaveBeenCalledWith(
    "/auth/api/recover",
    expect.objectContaining({ method: "POST", headers: expect.objectContaining({ "x-csrf-token": "csrf-token" }) }),
  );
});

const superadminRole = {
  id: "role-super",
  name: "Superadmin",
  kind: "superadmin",
  grants: [],
  revision: 1,
};
const adminRole = {
  id: "role-admin",
  name: "Admin",
  kind: "admin",
  grants: [],
  revision: 1,
};
const memberRole = {
  id: "role-member",
  name: "Tenant Member",
  kind: null,
  grants: [{ permission: "calls.read", scope: "assigned_tenants" }],
  revision: 2,
};
const owner = {
  id: "user-1",
  email: "owner@example.test",
  roleId: "role-super",
  enabled: true,
  memberships: [],
};
const member = {
  id: "user-2",
  email: "member@example.test",
  roleId: "role-member",
  enabled: true,
  memberships: [{ tenantId: "acme_demo_000001", access: "read" }],
};
const tenantDirectory = {
  items: [{ tenant_key: "acme_demo_000001", name: "Acme", created_at: "2026-09-17T01:00:00Z" }],
  pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
};
const userPage = (users: unknown[]) => ({
  users,
  pagination: { page: 1, page_size: 25, total: users.length, total_pages: 1 },
});

function sessionFetch(role: typeof superadminRole | typeof memberRole = superadminRole, user: typeof owner | typeof member = owner) {
  const fetchImpl: Mock<(input: RequestInfo | URL, init?: RequestInit) => Promise<Response>> = vi.fn(
    (input: RequestInfo | URL) => {
      const path = String(input);
      if (path === "/admin/api/session") return response({ user, role });
      if (path === "/api/role-options?page=1") return response(rolePage([superadminRole, adminRole, memberRole]));
      if (path === "/api/roles?page=1") return response(rolePage([superadminRole, adminRole, memberRole]));
      if (path.startsWith("/api/roles/")) {
        const selected = [superadminRole, adminRole, memberRole].find(role => path.endsWith("/" + role.id));
        return selected ? response({role:selected, affected_users:0}) : response({},404);
      }
      if (path.startsWith("/api/users")) return response(userPage([owner, member]));
      if (path.startsWith("/api/tenants")) return response(tenantDirectory);
      if (path === "/auth/logout") return response({ ok: true });
      return response({}, 404);
    },
  );
  return fetchImpl;
}

test("account route saves email with current-password confirmation and CSRF", async () => {
  window.history.replaceState({}, "", "/account");
  const fetchImpl = sessionFetch();
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByRole("heading", { name: "Your account" })).toBeVisible();
  fireEvent.change(screen.getByLabelText("Email"), {
    target: { value: "new.owner@example.test" },
  });
  fireEvent.change(screen.getByLabelText("Current password"), {
    target: { value: "an example passphrase" },
  });
  fetchImpl.mockImplementationOnce((input: RequestInfo | URL) => {
    expect(String(input)).toBe("/admin/api/account");
    return noContent();
  });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));

  await waitFor(() =>
    expect(fetchImpl).toHaveBeenCalledWith(
      "/admin/api/account",
      expect.objectContaining({
        method: "PATCH",
        headers: expect.objectContaining({ "x-csrf-token": "csrf-token" }),
      }),
    ),
  );
  const call = fetchImpl.mock.calls.find((args) => String(args[0]) === "/admin/api/account");
  expect(JSON.parse(String(call?.[1]?.body))).toEqual({
    email: "new.owner@example.test",
    current_password: "an example passphrase",
  });
  expect(await screen.findByText("Account updated.")).toBeVisible();
});

test.each([
  ["Superadmin", superadminRole, owner],
  ["Admin", adminRole, { ...owner, roleId: adminRole.id }],
  ["member", memberRole, member],
  ["unassigned member", { ...memberRole, grants: [] }, { ...member, memberships: [] }],
])("%s can directly load personal connections and navigate to their account", async (_name, role, user) => {
  window.history.replaceState({}, "", "/account/connections");
  const base = sessionFetch(role, user);
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) =>
    String(input) === "/api/account/connections" ? response({ connections: [] }) : base(input, init));
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);
  expect(await screen.findByRole("heading", { name: "Your connections" })).toBeVisible();
  expect(await screen.findByText("No connected clients.")).toBeVisible();
  expect(screen.getByRole("link", { name: "Your connections" })).toHaveAttribute("aria-current", "page");
  expect(screen.queryByRole("link", { name: "My account" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("link", { name: "Your account" }));
  expect(await screen.findByRole("heading", { name: "Your account" })).toBeVisible();
  expect(screen.getByLabelText("Email")).toHaveValue(user.email);
  expect(screen.queryByRole("heading", { name: "Connected clients" })).not.toBeInTheDocument();
  expect(fetchImpl.mock.calls.filter(([url]) => String(url) === "/api/account/connections")).toHaveLength(1);
  if (!role.kind) expect(screen.queryByRole("link", { name: "Users" })).not.toBeInTheDocument();
});

test("connections list expiry invokes the ordinary session-expiry handler", async () => {
  window.history.replaceState({}, "", "/account/connections");
  const base = sessionFetch();
  const expired = vi.fn();
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) =>
    String(input) === "/api/account/connections" ? response({ error: { code: "session_required" } }, 401) : base(input, init));
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} onSessionExpired={expired} />);
  await waitFor(() => expect(expired).toHaveBeenCalledOnce());
});

test("an incorrect current password preserves the account form and allows retry", async () => {
  window.history.replaceState({}, "", "/account");
  const base = sessionFetch();
  let attempts = 0;
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input) === "/admin/api/account") return ++attempts === 1
      ? response({ error: { code: "invalid_current_password" } }, 422) : noContent();
    return base(input, init);
  });
  const expired = vi.fn();
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} onSessionExpired={expired} />);
  fireEvent.change(await screen.findByLabelText("Email"), { target: { value: "edited@example.test" } });
  fireEvent.change(screen.getByLabelText("Current password"), { target: { value: "incorrect password" } });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  expect(await screen.findByRole("alert")).toHaveTextContent("Current password is incorrect");
  expect(expired).not.toHaveBeenCalled();
  expect(screen.getByLabelText("Email")).toHaveValue("edited@example.test");
  expect(screen.getByLabelText("Current password")).toHaveValue("");
  fireEvent.change(screen.getByLabelText("Current password"), { target: { value: "correct password" } });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  expect(await screen.findByText("Account updated.")).toBeVisible();
});

test("account password changes explain the revoked session and redirect to sign in", async () => {
  window.history.replaceState({}, "", "/account");
  const fetchImpl = sessionFetch();
  fetchImpl.mockImplementation((input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: owner, role: superadminRole });
    if (path === "/api/role-options?page=1") return response(rolePage([superadminRole, adminRole, memberRole]));
    if (path === "/api/roles?page=1") return response(rolePage([superadminRole, adminRole, memberRole]));
      if (path.startsWith("/api/roles/")) {
        const selected = [superadminRole, adminRole, memberRole].find(role => path.endsWith("/" + role.id));
        return selected ? response({role:selected, affected_users:0}) : response({},404);
      }
    if (path === "/admin/api/account" && init?.method === "PATCH") {
      expect(JSON.parse(String(init.body))).toEqual({
        email: "owner@example.test",
        current_password: "an example passphrase",
        password: "a brand new passphrase here",
        password_confirmation: "a brand new passphrase here",
      });
      return response({ user: owner });
    }
    if (path === "/auth/api/status") return response({ status: "complete" });
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByRole("heading", { name: "Your account" })).toBeVisible();
  fireEvent.change(screen.getByLabelText("Current password"), {
    target: { value: "an example passphrase" },
  });
  fireEvent.click(screen.getByRole("checkbox", { name: "Change password" }));
  fireEvent.change(screen.getByLabelText("New password"), {
    target: { value: "a brand new passphrase here" },
  });
  fireEvent.change(screen.getByLabelText("Confirm password"), {
    target: { value: "a brand new passphrase here" },
  });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));

  await waitFor(() => expect(window.location.pathname).toBe("/auth/login"));
  expect(await screen.findByRole("heading", { name: "Sign in to Vxpipe" })).toBeVisible();
  expect(await screen.findByText(/sessions were signed out/i)).toBeVisible();
  cleanup();
});

test("stale access sessions expire to the login page", async () => {
  window.history.replaceState({}, "", "/account");
  const expired = vi.fn();
  render(
    <App
      csrfToken="csrf-token"
      fetchImpl={() => response({ error: { code: "session_required" } }, 401)}
      onSessionExpired={expired}
    />,
  );
  await waitFor(() => expect(expired).toHaveBeenCalledOnce());
});

test("user creation sends password confirmation, role and tenant mapping", async () => {
  window.history.replaceState({}, "", "/users/new");
  const fetchImpl = sessionFetch();
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByRole("heading", { name: "Create user" })).toBeVisible();
  fireEvent.change(screen.getByLabelText("Email"), {
    target: { value: "new.user@example.test" },
  });
  fireEvent.change(screen.getByLabelText("Password"), {
    target: { value: "an example passphrase" },
  });
  fireEvent.change(screen.getByLabelText("Confirm password"), {
    target: { value: "an example passphrase" },
  });
  fireEvent.click(await screen.findByRole("button", { name: "Add tenants" }));
  fireEvent.click(screen.getByRole("checkbox", { name: /Acme/ }));
  fireEvent.click(screen.getByRole("button", { name: "Done" }));
  fetchImpl.mockImplementationOnce((input: RequestInfo | URL, init?: RequestInit) => {
    expect(String(input)).toBe("/api/users");
    expect(init?.method).toBe("POST");
    expect(JSON.parse(String(init?.body))).toEqual({
      email: "new.user@example.test",
      password: "an example passphrase",
      password_confirmation: "an example passphrase",
      role_id: "role-member",
      memberships: [{ tenant_key: "acme_demo_000001", access: "read" }],
    });
    return response(
      {
        user: {
          id: "user-9",
          email: "new.user@example.test",
          roleId: "role-member",
          enabled: true,
          memberships: [{ tenantId: "acme_demo_000001", access: "read" }],
        },
      },
      201,
    );
  });
  fireEvent.click(screen.getByRole("button", { name: "Create user" }));

  await waitFor(() =>
    expect(window.location.pathname).toBe("/users/user-9"),
  );
});

test("an Admin sees privileged user details read-only with a working back link", async () => {
  window.history.replaceState({}, "", "/users/user-1");
  const fetchImpl = sessionFetch(adminRole, {
    ...owner,
    id: "user-3",
    email: "admin@example.test",
    roleId: "role-admin",
  });
  fetchImpl.mockImplementation((input: RequestInfo | URL) => {
    const path = String(input);
    if (path === "/admin/api/session")
      return response({
        user: { ...owner, id: "user-3", email: "admin@example.test", roleId: "role-admin" },
        role: adminRole,
      });
    if (path === "/api/role-options?page=1") return response(rolePage([superadminRole, adminRole, memberRole]));
    if (path === "/api/roles?page=1") return response(rolePage([superadminRole, adminRole, memberRole]));
      if (path.startsWith("/api/roles/")) {
        const selected = [superadminRole, adminRole, memberRole].find(role => path.endsWith("/" + role.id));
        return selected ? response({role:selected, affected_users:0}) : response({},404);
      }
    if (path === "/api/users/user-1") return response({ user: owner });
    if (path.startsWith("/api/tenants")) return response(tenantDirectory);
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByText("This account is read-only for your role.")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Save changes" })).not.toBeInTheDocument();
  expect(screen.queryByRole("link", { name: "Reset password" })).not.toBeInTheDocument();
  expect(screen.getByRole("link", { name: "Back to users" })).toHaveAttribute(
    "href",
    "/users",
  );
});

test("superadmin edits save through PATCH and the reset route posts a replacement", async () => {
  window.history.replaceState({}, "", "/users/user-2");
  const fetchImpl = sessionFetch();
  fetchImpl.mockImplementation((input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: owner, role: superadminRole });
    if (path === "/api/role-options?page=1") return response(rolePage([superadminRole, adminRole, memberRole]));
    if (path === "/api/roles?page=1") return response(rolePage([superadminRole, adminRole, memberRole]));
      if (path.startsWith("/api/roles/")) {
        const selected = [superadminRole, adminRole, memberRole].find(role => path.endsWith("/" + role.id));
        return selected ? response({role:selected, affected_users:0}) : response({},404);
      }
    if (path === "/api/users/user-2") {
      if (init?.method === "PATCH") {
        expect(JSON.parse(String(init.body))).toMatchObject({ email: "member@example.test" });
        return response({ user: member });
      }
      return response({ user: member });
    }
    if (path.startsWith("/api/tenants")) return response(tenantDirectory);
    if (path === "/api/users/user-2/reset-password") return noContent();
    return response({}, 404);
  });
  const view = render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByRole("heading", { name: "User details" })).toBeVisible();
  expect(screen.getByRole("link", { name: "Reset password" })).toHaveAttribute(
    "href",
    "/users/user-2/reset-password",
  );
  await waitFor(() => expect(screen.getByRole("button", { name: "Save changes" })).toBeEnabled());
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  await waitFor(() =>
    expect(fetchImpl).toHaveBeenCalledWith(
      "/api/users/user-2",
      expect.objectContaining({ method: "PATCH" }),
    ),
  );

  view.unmount();
  cleanup();
  window.history.replaceState({}, "", "/users/user-2/reset-password");
  const resetFetch = fetchImpl;
  render(<App csrfToken="csrf-token" fetchImpl={resetFetch} />);
  expect(await screen.findByRole("heading", { name: "Reset password" })).toBeVisible();
  fireEvent.change(screen.getByLabelText("New password"), {
    target: { value: "an example passphrase" },
  });
  fireEvent.change(screen.getByLabelText("Confirm password"), {
    target: { value: "a different passphrase" },
  });
  fireEvent.click(screen.getByRole("button", { name: "Set password" }));
  expect(screen.getByRole("alert")).toHaveTextContent("Passwords do not match");
  expect(resetFetch).not.toHaveBeenCalledWith(
    "/api/users/user-2/reset-password",
    expect.anything(),
  );
  fireEvent.change(screen.getByLabelText("Confirm password"), {
    target: { value: "an example passphrase" },
  });
  fireEvent.click(screen.getByRole("button", { name: "Set password" }));
  await waitFor(() =>
    expect(resetFetch).toHaveBeenCalledWith(
      "/api/users/user-2/reset-password",
      expect.objectContaining({
        method: "POST",
        headers: expect.objectContaining({ "x-csrf-token": "csrf-token" }),
      }),
    ),
  );
});

test("roles list links to details and creation navigates to the new role", async () => {  window.history.replaceState({}, "", "/roles");
  const fetchImpl = sessionFetch();
  fetchImpl.mockImplementation((input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: owner, role: superadminRole });
    if (path === "/api/roles" || path === "/api/roles?page=1") {
      if (init?.method === "POST") {
        expect(JSON.parse(String(init.body))).toMatchObject({ name: "Support" });
        return response(
          { role: { ...memberRole, id: "role-new", name: "Support", revision: 1 } },
          201,
        );
      }
      return response(rolePage([superadminRole, adminRole, memberRole]));
    }
    if (path.startsWith("/api/roles/")) {
      const id = path.split("/").pop();
      const role = [superadminRole, adminRole, memberRole].find((entry) => entry.id === id) ?? memberRole;
      return response({ role, affected_users: 1 });
    }
    if (path.startsWith("/api/users")) return response(userPage([owner, member]));
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByRole("heading", { name: "Roles", level: 1 })).toBeVisible();
  expect(screen.getByRole("link", { name: /Tenant Member/ })).toHaveAttribute(
    "href",
    "/roles/role-member",
  );
  fireEvent.click(screen.getByRole("button", { name: "Create role" }));
  expect(await screen.findByRole("heading", { name: "Create role" })).toBeVisible();
  fireEvent.change(screen.getByLabelText("Role name"), { target: { value: "Support" } });
  fireEvent.click(screen.getByRole("button", { name: "Create role" }));
  await waitFor(() =>
    expect(window.location.pathname).toBe("/roles/role-new"),
  );
  cleanup();
});

test("roles list shows authoritative affected-user counts without scanning users", async () => {
  window.history.replaceState({}, "", "/roles");
  const requestedUsers = vi.fn();
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: owner, role: superadminRole });
    if (path === "/api/roles?page=1" && (!init?.method || init.method === "GET"))
      return response(rolePage([superadminRole, memberRole]));
    if (path === "/api/roles/role-super") return response({ role: superadminRole, affected_users: 7 });
    if (path === "/api/roles/role-member") return response({ role: memberRole, affected_users: 0 });
    if (path.startsWith("/api/users")) {
      requestedUsers();
      return response(userPage([]));
    }
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByRole("heading", { name: "Roles", level: 1 })).toBeVisible();
  expect(await screen.findByText("Users: 7")).toBeVisible();
  expect(await screen.findByText("Users: 0")).toBeVisible();
  expect(requestedUsers).not.toHaveBeenCalled();
  cleanup();
});

test("role updates send the server revision and stale edits ask for a reload", async () => {
  window.history.replaceState({}, "", "/roles/role-member");
  const detailFetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: owner, role: superadminRole });
    if (path === "/api/roles/role-member") {
      if (init?.method === "PATCH") {
        const body = JSON.parse(String(init.body));
        expect(body.expected_revision).toBe(2);
        return response({ error: { code: "stale" } }, 409);
      }
      return response({ role: memberRole, affected_users: 3 });
    }
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={detailFetch} />);
  expect(await screen.findByText(/Saving affects 3 users/)).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Save role" }));
  expect(await screen.findByRole("alert")).toHaveTextContent(/changed elsewhere|Reload/);
  cleanup();
});

test("role deletion confirms before sending DELETE and returns to the list", async () => {
  window.history.replaceState({}, "", "/roles/role-member");
  const detailFetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: owner, role: superadminRole });
    if (path === "/api/roles/role-member") {
      if (init?.method === "DELETE") return noContent();
      return response({ role: memberRole, affected_users: 0 });
    }
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={detailFetch} />);
  expect(await screen.findByRole("button", { name: "Delete role" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Delete role" }));
  fireEvent.click(screen.getByRole("button", { name: "Confirm delete" }));
  await waitFor(() =>
    expect(detailFetch).toHaveBeenCalledWith(
      "/api/roles/role-member",
      expect.objectContaining({ method: "DELETE" }),
    ),
  );
  await waitFor(() => expect(window.location.pathname).toBe("/roles"));
});

test("sign out posts to the logout endpoint with CSRF before leaving", async () => {
  window.history.replaceState({}, "", "/users");
  const fetchImpl = sessionFetch();
  const originalLocation = window.location;
  const assign = vi.fn();
  Object.defineProperty(window, "location", {
    value: { ...originalLocation, assign },
    configurable: true,
  });
  try {
    render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

    expect(await screen.findByRole("heading", { name: "Users", level: 1 })).toBeVisible();
    expect(fetchImpl).toHaveBeenCalledWith("/api/role-options?page=1", expect.any(Object));
  expect(fetchImpl.mock.calls.some(([input]) => String(input).startsWith("/api/roles"))).toBe(false);
    fireEvent.click(screen.getByRole("button", { name: "Logout" }));
    await waitFor(() =>
      expect(fetchImpl).toHaveBeenCalledWith(
        "/auth/logout",
        expect.objectContaining({
          method: "POST",
          headers: expect.objectContaining({ "x-csrf-token": "csrf-token" }),
        }),
      ),
    );
    await waitFor(() => expect(assign).toHaveBeenCalledWith("/auth/login"));
  } finally {
    Object.defineProperty(window, "location", { value: originalLocation, configurable: true });
  }
});

test("failed sign-out keeps the user on the page and explains the failure", async () => {
  window.history.replaceState({}, "", "/users");
  const ordinaryFetch = sessionFetch();
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) =>
    String(input) === "/auth/logout"
      ? response({ error: { code: "unavailable" } }, 503)
      : ordinaryFetch(input, init),
  );
  const originalLocation = window.location;
  const assign = vi.fn();
  Object.defineProperty(window, "location", {
    value: { ...originalLocation, assign },
    configurable: true,
  });
  try {
    render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);
    expect(await screen.findByRole("heading", { name: "Users", level: 1 })).toBeVisible();
    fireEvent.click(screen.getByRole("button", { name: "Logout" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(/Logout failed/);
    expect(assign).not.toHaveBeenCalled();
  } finally {
    Object.defineProperty(window, "location", { value: originalLocation, configurable: true });
  }
});

test("users.read-only viewers keep directory filters through the role-options endpoint", async () => {
  window.history.replaceState({}, "", "/users");
  const readerRole = {
    id: "role-reader",
    name: "Custom directory access",
      kind: null,
    grants: [{ permission: "users.read", scope: "installation" }],
    revision: 1,
  };
  const reader = { ...member, id: "user-7", email: "reader@example.test", roleId: "role-reader", memberships: [] };
  const fetchImpl = vi.fn((input: RequestInfo | URL) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: reader, role: readerRole });
    if (path === "/api/roles") return response({ error: { code: "forbidden" } }, 403);
    if (path === "/api/role-options?page=1")
      return response({
        roles: [
          { id: "role-super", name: "Superadmin", kind: "superadmin" },
          { id: "role-reader", name: "Custom directory access", kind: null },
        ],
        pagination: { page: 1, page_size: 25, total: 2, total_pages: 1 },
      });
    if (path.startsWith("/api/users")) return response(userPage([reader]));
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByRole("heading", { name: "Users", level: 1 })).toBeVisible();
  expect(fetchImpl).toHaveBeenCalledWith("/api/role-options?page=1", expect.any(Object));
  expect(fetchImpl.mock.calls.some(([input]) => String(input).startsWith("/api/roles"))).toBe(false);
  expect(await screen.findByRole("option", { name: "Superadmin" })).toBeVisible();
  expect(await screen.findByRole("table", { name: "Users" })).toBeVisible();
  expect(document.querySelector("a.access-user-link")).toHaveAttribute(
    "href",
    "/users/user-7",
  );
  expect(screen.getAllByText("reader@example.test")[0]).toBeVisible();
  expect(screen.queryByRole("button", { name: "Create user" })).not.toBeInTheDocument();
});

test("unknown role filters keep the URL and explain the empty directory", async () => {
  window.history.replaceState({}, "", "/users?role=no-such-role");
  const fetchImpl = vi.fn((input: RequestInfo | URL) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: owner, role: superadminRole });
    if (path === "/api/role-options?page=1") return response(rolePage([superadminRole, adminRole, memberRole]));
    if (path === "/api/roles?page=1") return response(rolePage([superadminRole, adminRole, memberRole]));
      if (path.startsWith("/api/roles/")) {
        const selected = [superadminRole, adminRole, memberRole].find(role => path.endsWith("/" + role.id));
        return selected ? response({role:selected, affected_users:0}) : response({},404);
      }
    if (path.startsWith("/api/users"))
      return response({ error: { code: "unknown_role" } }, 422);
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByText("Unknown role filter")).toBeVisible();
  expect(window.location.pathname + window.location.search).toBe("/users?role=no-such-role");
});

const readMemberRole = {
  id: "role-member",
  name: "Tenant Member",
  kind: null,
  grants: [
    { permission: "calls.read", scope: "assigned_tenants" },
    { permission: "flows.read", scope: "assigned_tenants" },
  ],
  revision: 2,
};

test("read-only members get a capability-derived workspace without creation controls", async () => {
  window.history.replaceState({}, "", "/admin/tenants/acme_demo_000001/flows");
  const reader = {
    ...member,
    roleId: "role-member",
    memberships: [{ tenantId: "acme_demo_000001", access: "read" }],
  };
  const fetchImpl = vi.fn((input: RequestInfo | URL) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: reader, role: readMemberRole });
    if (path.startsWith("/api/tenants/acme_demo_000001/flows"))
      return response({
        tenant: { key: "acme_demo_000001", name: "Acme" },
        flows: [],
        pagination: { page: 1, page_size: 25, total: 0, total_pages: 0 },
      });
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByText("No flows yet")).toBeVisible();
  expect(screen.queryByRole("link", { name: "New flow" })).not.toBeInTheDocument();
  expect(screen.getByRole("link", { name: "Calls" })).toHaveAttribute(
    "href",
    "/t/acme_demo_000001/calls",
  );
  expect(screen.queryByRole("link", { name: "Platform Integrations" })).not.toBeInTheDocument();
  expect(screen.getByRole("link", { name: "Settings" })).toHaveAttribute("href", "/account");
  expect(screen.queryByRole("link", { name: "Users" })).not.toBeInTheDocument();
  expect(screen.queryByRole("link", { name: "Roles" })).not.toBeInTheDocument();
  expect(screen.queryByRole("link", { name: "Platform Integrations" })).not.toBeInTheDocument();
  cleanup();
});

test("zero-assignment members stay on the directory instead of forbidden onboarding", async () => {
  window.history.replaceState({}, "", "/admin");
  const unassigned = { ...member, memberships: [] };
  const fetchImpl = vi.fn((input: RequestInfo | URL) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: unassigned, role: memberRole });
    if (path.startsWith("/api/tenants?"))
      return response({
        items: [],
        pagination: { page: 1, page_size: 25, total: 0, total_pages: 0 },
      });
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByText("No tenants yet")).toBeVisible();
  expect(window.location.pathname).toBe("/tenants");
  cleanup();
});

test("sidebar exposes account and platform links matching authority", async () => {
  window.history.replaceState({}, "", "/admin");
  const adminUser = { ...owner, id: "user-3", email: "admin@example.test", roleId: "role-admin" };
  const fetchImpl = vi.fn((input: RequestInfo | URL) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({ user: adminUser, role: adminRole });
    if (path.startsWith("/api/tenants?")) return response(tenantDirectory);
    return response({}, 404);
  });
  render(<App csrfToken="csrf-token" fetchImpl={fetchImpl} />);

  expect(await screen.findByRole("heading", { name: "Tenants" })).toBeVisible();
  fireEvent.click(screen.getByRole("link", { name: "Settings" }));
  await screen.findByRole("link", { name: "Back to tenants" });
  expect(screen.getByRole("link", { name: "Your account" })).toHaveAttribute("href", "/account");
  expect(screen.queryByRole("combobox", { name: "Switch tenant" })).not.toBeInTheDocument();
  expect(screen.getByRole("link", { name: "Users" })).toHaveAttribute("href", "/users");
  expect(screen.getByRole("link", { name: "Roles" })).toHaveAttribute("href", "/roles");
  expect(screen.getByRole("link", { name: "Platform Integrations" })).toHaveAttribute(
    "href",
    "/platform/services",
  );
  cleanup();
});

function rolePage(roles: unknown[]) {
  return { roles, pagination: { page: 1, page_size: 25, total: roles.length, total_pages: roles.length ? 1 : 0 } };
}

test("role directory pages explicitly and only fetches counts for the visible page", async () => {
  window.history.replaceState({}, "", "/roles");
  const fetchImpl = vi.fn((input: RequestInfo | URL) => {
    const path = String(input);
    if (path === "/admin/api/session") return response({user: owner, role: superadminRole});
    if (path === "/api/roles?page=1") return response({roles:[superadminRole], pagination:{page:1,page_size:1,total:2,total_pages:2}});
    if (path === "/api/roles?page=2") return response({roles:[memberRole], pagination:{page:2,page_size:1,total:2,total_pages:2}});
    if (path === "/api/roles/role-super") return response({role:superadminRole,affected_users:7});
    if (path === "/api/roles/role-member") return response({role:memberRole,affected_users:2});
    return response({},404);
  });
  render(<App csrfToken="csrf" fetchImpl={fetchImpl}/>);
  expect(await screen.findByText("Users: 7")).toBeVisible();
  expect(fetchImpl).not.toHaveBeenCalledWith("/api/roles?page=2", expect.anything());
  expect(fetchImpl).not.toHaveBeenCalledWith("/api/roles/role-member", expect.anything());
  fireEvent.click(screen.getByRole("button", {name:"Next page"}));
  expect(await screen.findByText("Users: 2")).toBeVisible();
  expect(window.location.search).toBe("?page=2");
  expect(screen.queryByText("Users: 7")).not.toBeInTheDocument();
});

test("the role directory distinguishes missing counts from zero users", async () => {
  window.history.replaceState({}, "", "/roles");
  const fetcher = sessionFetch();
  render(<App csrfToken="fixture" fetchImpl={(input, init) =>
    String(input) === "/api/roles/role-member" ? response({}, 503) : fetcher(input, init)
  } />);
  expect(await screen.findByText("Users: see details")).toBeVisible();
  expect(screen.getAllByText("Users: 0")).toHaveLength(2);
});
