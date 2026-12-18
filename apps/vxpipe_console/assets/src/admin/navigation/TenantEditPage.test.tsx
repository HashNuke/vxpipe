import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { MemoryRouter, Route, Routes, useLocation } from "react-router";
import { TenantEditForm, TenantEditPage } from "./TenantEditPage";
import { NavigationApi } from "./navigationApi";
import { WorkspaceDirectory } from "./WorkspacePages";
import { NavigationContext } from "./navigationContext";
import { TenantDirectoryView } from "./TenantDirectoryView";
import { TenantCreationForm } from "./TenantCreationPage";
import { roles, users } from "../authentication/fixtures";

afterEach(() => cleanup());

function chooseTimezone(search: string, option: RegExp) {
  fireEvent.click(screen.getByRole("combobox", { name: "Timezone" }));
  fireEvent.change(screen.getByRole("combobox", { name: "Search timezones" }), { target: { value: search } });
  fireEvent.click(screen.getByRole("option", { name: option }));
}

const strictDetail = (overrides: Record<string, unknown> = {}) => ({
  tenant: { key: "acme_demo_000001", name: "Acme", timezone: "UTC", ...overrides },
});

const detail = strictDetail;

const response = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status });

function editRoute({ session, sessionUnavailable = false, fetchImpl }: {
  session: { user: typeof users[number]; role: typeof roles[number] } | undefined;
  sessionUnavailable?: boolean;
  fetchImpl: (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;
}) {
  const api = new NavigationApi(fetchImpl, "csrf-token");
  const fail = vi.fn();
  const refresh = vi.fn();
  const contextValue = {
    api,
    data: { directoryPath: "/tenants", directoryAccess: true, landingPath: "/tenants" } as never,
    session: session as never,
    sessionUnavailable,
    refresh,
    fail,
  };
  function Location() {
    return <div data-testid="current-route">{useLocation().pathname}</div>;
  }
  render(
    <MemoryRouter initialEntries={["/tenants/acme_demo_000001/edit"]}>
      <NavigationContext.Provider value={contextValue as never}>
        <Routes>
          <Route path="/tenants" element={<WorkspaceDirectory />} />
          <Route path="/tenants/:tenantKey/edit" element={<TenantEditPage />} />
        </Routes>
        <Location />
      </NavigationContext.Provider>
    </MemoryRouter>,
  );
  return { api, fail, refresh };
}

test("authorized production route loads the strict envelope without fetching before the session", async () => {
  const fetchImpl = vi.fn(() => Promise.resolve(response(strictDetail())));
  const { fail, refresh } = editRoute({ session: undefined, sessionUnavailable: false, fetchImpl });
  expect(screen.getByRole("status")).toHaveTextContent(/Loading tenant/i);
  expect(fetchImpl).not.toHaveBeenCalled();
  cleanup();
  const authorizedFetch = vi.fn(() => Promise.resolve(response(strictDetail())));
  editRoute({ session: { user: users[0], role: roles[0] }, fetchImpl: authorizedFetch });
  expect(await screen.findByLabelText("Tenant name")).toHaveValue("Acme");
  expect(authorizedFetch).toHaveBeenCalledWith("/admin/api/tenants/acme_demo_000001", expect.objectContaining({ credentials: "same-origin", cache: "no-store" }));
  expect(fail).not.toHaveBeenCalled();
  expect(refresh).not.toHaveBeenCalled();
});

test("missing and denied tenants stay stable without a global refresh", async () => {
  for (const [status, heading] of [[404, /not found/i], [403, /Access unavailable/i]] as const) {
    cleanup();
    const fetchImpl = vi.fn(() => Promise.resolve(response({}, status)));
    const { fail, refresh } = editRoute({ session: { user: users[0], role: roles[0] }, fetchImpl });
    expect(await screen.findByRole("heading", { name: heading })).toBeVisible();
    expect(screen.getByRole("link", { name: "Back to tenants" })).toHaveAttribute("href", "/tenants");
    expect(fail).not.toHaveBeenCalled();
    expect(refresh).not.toHaveBeenCalled();
  }
});

test("invalid envelopes stay stable without a global refresh", async () => {
  const fetchImpl = vi.fn(() => Promise.resolve(response({ tenant: { key: "acme_demo_000001", name: "Acme" } })));
  const { fail, refresh } = editRoute({ session: { user: users[0], role: roles[0] }, fetchImpl });
  expect(await screen.findByRole("heading", { name: /unavailable/i })).toBeVisible();
  expect(fail).not.toHaveBeenCalled();
  expect(refresh).not.toHaveBeenCalled();
});

test("denied roles never fetch the detail and show access unavailable", async () => {
  const fetchImpl = vi.fn(() => Promise.resolve(response(strictDetail())));
  const { fail, refresh } = editRoute({ session: { user: users[4], role: roles[3] }, fetchImpl });
  expect(await screen.findByRole("heading", { name: /Access unavailable/i })).toBeVisible();
  expect(fetchImpl).not.toHaveBeenCalled();
  expect(fail).not.toHaveBeenCalled();
  expect(refresh).not.toHaveBeenCalled();
});

test("saving returns to the tenant directory without a global refresh", async () => {
  let completeSave!: (result: Response) => void;
  const pendingSave = new Promise<Response>((resolve) => { completeSave = resolve; });
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === "PATCH") {
      expect(JSON.parse(String(init.body))).toEqual({ name: "Acme updated", timezone: "America/New_York" });
      expect(init.headers).toMatchObject({ "x-csrf-token": "csrf-token" });
      return pendingSave;
    }
    if (String(input).startsWith("/api/tenants?")) {
      return Promise.resolve(response({ items: [], pagination: { page: 1, page_size: 25, total: 0, total_pages: 0 } }));
    }
    return Promise.resolve(response(strictDetail()));
  });
  const { fail, refresh } = editRoute({ session: { user: users[0], role: roles[0] }, fetchImpl });
  fireEvent.change(await screen.findByLabelText("Tenant name"), { target: { value: "Acme updated" } });
  chooseTimezone("New York", /New York/);
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  expect(screen.getByRole("button", { name: "Saving…" })).toBeDisabled();
  expect(screen.queryByRole("status", { name: "Notification" })).not.toBeInTheDocument();
  completeSave(response(strictDetail({ name: "Acme updated", timezone: "America/New_York" })));
  await waitFor(() => expect(screen.getByRole("heading", { name: "Tenants" })).toBeVisible());
  expect(await screen.findByRole("status", { name: "Notification" })).toHaveTextContent("Tenant changes saved.");
  expect(fetchImpl).toHaveBeenCalledWith("/admin/api/tenants/acme_demo_000001", expect.objectContaining({ method: "PATCH" }));
  expect(fail).not.toHaveBeenCalled();
  expect(refresh).not.toHaveBeenCalled();
});

test("validation failures never trigger a global refresh", async () => {
  const fetchImpl = vi.fn((_input: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === "PATCH") return Promise.resolve(response({ error: { code: "invalid_tenant_name" } }, 422));
    return Promise.resolve(response(strictDetail()));
  });
  const { fail, refresh } = editRoute({ session: { user: users[0], role: roles[0] }, fetchImpl });
  fireEvent.change(await screen.findByLabelText("Tenant name"), { target: { value: "Acme updated" } });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  expect(await screen.findByRole("alert")).toHaveTextContent(/Could not save/i);
  expect(fail).not.toHaveBeenCalled();
  expect(refresh).not.toHaveBeenCalled();
  expect(screen.queryByRole("heading", { name: "Tenants" })).not.toBeInTheDocument();
});

test("copies the plain-text key below the form without saving draft changes", async () => {
  const writeText = vi.fn().mockResolvedValue(undefined);
  const onSave = vi.fn();
  const original = Object.getOwnPropertyDescriptor(navigator, "clipboard");
  Object.defineProperty(navigator, "clipboard", { configurable: true, value: { writeText } });
  try {
    render(<TenantEditForm tenantKey="acme_demo_000001" initialName="Acme" initialTimezone="UTC" onCancel={() => {}} onSave={onSave} />);
    const name = screen.getByLabelText("Tenant name");
    const timezone = screen.getByLabelText("Timezone");
    const form = name.closest("form")!;
    expect(form.elements[0]).toBe(name);
    fireEvent.change(name, { target: { value: "Draft name" } });
    chooseTimezone("New York", /New York/);
    const key = screen.getByText("acme_demo_000001");
    const copy = screen.getByRole("button", { name: "Copy tenant key" });
    expect(form).not.toContainElement(key);
    expect(form).not.toContainElement(copy);
    expect(form.compareDocumentPosition(key) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    fireEvent.click(copy);
    expect(await screen.findByText("Copied")).toBeVisible();
    expect(writeText).toHaveBeenCalledWith("acme_demo_000001");
    expect(onSave).not.toHaveBeenCalled();
    expect(name).toHaveValue("Draft name");
    expect(timezone).toHaveTextContent(/Eastern/);
  } finally {
    if (original) Object.defineProperty(navigator, "clipboard", original);
    else Reflect.deleteProperty(navigator, "clipboard");
  }
});

test("edit form shows no hint before input and validates the trimmed name after input", () => {
  render(<TenantEditForm tenantKey="acme_demo_000001" initialName="Acme" initialTimezone="UTC" onCancel={() => {}} onSave={async () => {}} />);
  expect(screen.queryByText(/at least 3/i)).not.toBeInTheDocument();
  fireEvent.change(screen.getByLabelText("Tenant name"), { target: { value: "  ab  " } });
  expect(screen.getByText(/at least 3/i)).toBeVisible();
  expect(screen.getByRole("button", { name: "Save changes" })).toBeDisabled();
  fireEvent.change(screen.getByLabelText("Tenant name"), { target: { value: "  Acme  " } });
  expect(screen.queryByText(/at least 3/i)).not.toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Save changes" })).not.toBeDisabled();
});

test("timezone dropdown shows readable places and keeps IANA values", () => {
  render(<TenantEditForm tenantKey="acme_demo_000001" initialName="Acme" initialTimezone="UTC" onCancel={() => {}} onSave={async () => {}} />);
  const timezone = screen.getByRole("combobox", { name: "Timezone" });
  fireEvent.click(timezone);
  fireEvent.change(screen.getByRole("combobox", { name: "Search timezones" }), { target: { value: "Mumbai" } });
  const india = screen.getByRole("option", { name: /GMT \+05:30 India(n)? Standard Time/i });
  expect(india).toHaveTextContent(/Mumbai/);
  fireEvent.click(india);
  expect(timezone).toHaveTextContent(/GMT \+05:30/);
});

test("fixed-offset timezone choices show the GMT offset once", () => {
  render(<TenantEditForm tenantKey="acme_demo_000001" initialName="Acme" initialTimezone="UTC" onCancel={() => {}} onSave={async () => {}} />);
  chooseTimezone("-09:00", /^GMT -09:00$/);
  expect(screen.getByRole("combobox", { name: "Timezone" })).toHaveTextContent(/^GMT -09:00$/);
});

test("edit form trims the name before saving", async () => {
  const onSave = vi.fn().mockResolvedValue(undefined);
  render(<TenantEditForm tenantKey="acme_demo_000001" initialName="Acme" initialTimezone="UTC" onCancel={() => {}} onSave={onSave} />);
  fireEvent.change(screen.getByLabelText("Tenant name"), { target: { value: "  Acme updated  " } });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  await waitFor(() => expect(onSave).toHaveBeenCalledWith({ name: "Acme updated", timezone: "UTC" }));
});

test("tenant detail coordinates GET and PATCH on the admin tenants path with a tenant envelope", async () => {
  const fetchImpl = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input);
    if (path === "/admin/api/tenants/acme_demo_000001" && (!init || !init.method || init.method === "GET")) return Promise.resolve(response(detail()));
    if (path === "/admin/api/tenants/acme_demo_000001" && init?.method === "PATCH") {
      expect(JSON.parse(String(init.body))).toEqual({ name: "Acme updated", timezone: "UTC" });
      return Promise.resolve(response(detail({ name: "Acme updated" })));
    }
    return Promise.resolve(response({}, 404));
  });
  const api = new NavigationApi(fetchImpl, "csrf");
  const loaded = await api.tenantDetail("acme_demo_000001");
  expect(loaded).toMatchObject({ key: "acme_demo_000001", name: "Acme", timezone: "UTC" });
  const saved = await api.updateTenant("acme_demo_000001", { name: "  Acme updated  ", timezone: "UTC" });
  expect(saved).toMatchObject({ name: "Acme updated" });
  expect(fetchImpl).toHaveBeenCalledWith("/admin/api/tenants/acme_demo_000001", expect.objectContaining({ method: "PATCH" }));
});

test("tenant detail uses the strict tenant envelope without fallback fields", async () => {
  const strict = { tenant: { key: "acme_demo_000001", name: "Acme", timezone: "UTC" } };
  const api = new NavigationApi(vi.fn().mockResolvedValue(response(strict)), "csrf");
  await expect(api.tenantDetail("acme_demo_000001")).resolves.toMatchObject({ key: "acme_demo_000001", name: "Acme", timezone: "UTC" });
  for (const body of [
    { tenant: { key: "acme_demo_000001", name: "Acme" } },
    { tenant: { key: "acme_demo_000001", name: "Acme", timezone: "" } },
    { tenant: { key: "acme_demo_000001", name: "", timezone: "UTC" } },
    { tenant: { key: "", name: "Acme", timezone: "UTC" } },
    { tenant: { key: "acme_demo_000001", name: "Acme", timezone: "UTC", can_edit: true } },
    { tenant: { key: "acme_demo_000001", name: "Acme", timezone: "UTC", created_at: "2026-08-15T10:00:00Z" } },
    {},
  ]) {
    const rejecting = new NavigationApi(vi.fn().mockResolvedValue(response(body)), "csrf");
    await expect(rejecting.tenantDetail("acme_demo_000001")).rejects.toThrow();
  }
});

test("tenant update sends a flat body with CSRF and requires the strict envelope", async () => {
  const fetchImpl = vi.fn().mockResolvedValue(response({ tenant: { key: "acme_demo_000001", name: "Acme updated", timezone: "America/New_York" } }));
  const api = new NavigationApi(fetchImpl, "csrf-token");
  const saved = await api.updateTenant("acme_demo_000001", { name: "  Acme updated  ", timezone: "  America/New_York  " });
  expect(saved).toMatchObject({ key: "acme_demo_000001", name: "Acme updated", timezone: "America/New_York" });
  expect(fetchImpl).toHaveBeenCalledWith("/admin/api/tenants/acme_demo_000001", expect.objectContaining({
    method: "PATCH",
    credentials: "same-origin",
    headers: expect.objectContaining({ "x-csrf-token": "csrf-token", "content-type": "application/json" }),
    body: JSON.stringify({ name: "Acme updated", timezone: "America/New_York" }),
  }));
  const empty = new NavigationApi(vi.fn().mockResolvedValue(new Response("", { status: 200 })), "csrf-token");
  await expect(empty.updateTenant("acme_demo_000001", { name: "Acme", timezone: "UTC" })).rejects.toThrow();
  const missing = new NavigationApi(vi.fn().mockResolvedValue(response({ tenant: { key: "acme_demo_000001", name: "Acme" } })), "csrf-token");
  await expect(missing.updateTenant("acme_demo_000001", { name: "Acme", timezone: "UTC" })).rejects.toThrow();
});

test("tenant creation requires a trimmed minimum of 3 characters after input", () => {
  render(<TenantCreationForm onCancel={() => {}} onCreate={async () => {}} />);
  expect(screen.queryByText(/at least 3/i)).not.toBeInTheDocument();
  fireEvent.change(screen.getByRole("textbox", { name: "Give your tenant a name" }), { target: { value: "ab" } });
  expect(screen.getByText(/at least 3/i)).toBeVisible();
  expect(screen.getByRole("button", { name: "Create tenant" })).toBeDisabled();
});

test("tenant name inputs rely on grapheme validation instead of a native maxlength", () => {
  render(<TenantCreationForm onCancel={() => {}} onCreate={async () => {}} />);
  expect(screen.getByRole("textbox", { name: "Give your tenant a name" })).not.toHaveAttribute("maxlength");
  cleanup();
  render(<TenantEditForm tenantKey="acme_demo_000001" initialName="Acme" initialTimezone="UTC" onCancel={() => {}} onSave={async () => {}} />);
  expect(screen.getByLabelText("Tenant name")).not.toHaveAttribute("maxlength");
});

test("tenant name shows a separate max-length error only after entry", () => {
  render(<TenantEditForm tenantKey="acme_demo_000001" initialName="Acme" initialTimezone="UTC" onCancel={() => {}} onSave={async () => {}} />);
  expect(screen.queryByText(/no more than 256/i)).not.toBeInTheDocument();
  fireEvent.change(screen.getByLabelText("Tenant name"), { target: { value: "a".repeat(257) } });
  expect(screen.getByText(/no more than 256/i)).toBeVisible();
  expect(screen.getByRole("button", { name: "Save changes" })).toBeDisabled();
  cleanup();
  render(<TenantCreationForm onCancel={() => {}} onCreate={async () => {}} />);
  expect(screen.queryByText(/no more than 256/i)).not.toBeInTheDocument();
  fireEvent.change(screen.getByRole("textbox", { name: "Give your tenant a name" }), { target: { value: "a".repeat(257) } });
  expect(screen.getByText(/no more than 256/i)).toBeVisible();
});

test("legacy short names show no error until the user edits", () => {
  render(<TenantEditForm tenantKey="acme_demo_000001" initialName="AB" initialTimezone="UTC" onCancel={() => {}} onSave={async () => {}} />);
  expect(screen.queryByText(/at least 3/i)).not.toBeInTheDocument();
  fireEvent.change(screen.getByLabelText("Tenant name"), { target: { value: "AB " } });
  expect(screen.getByText(/at least 3/i)).toBeVisible();
});

test("an unknown saved timezone prompts for a replacement", () => {
  render(<TenantEditForm tenantKey="acme_demo_000001" initialName="Acme" initialTimezone="Not/AZone" onCancel={() => {}} onSave={async () => {}} />);
  const timezone = screen.getByRole("combobox", { name: "Timezone" });
  expect(timezone).toHaveTextContent("Select a timezone");
  expect(screen.getByRole("button", { name: "Save changes" })).toBeDisabled();
  chooseTimezone("Coordinated Universal", /Coordinated Universal/);
  expect(screen.getByRole("button", { name: "Save changes" })).toBeEnabled();
});

test("edit form exposes errors through labels and aria", () => {
  render(<TenantEditForm tenantKey="acme_demo_000001" initialName="Acme" initialTimezone="UTC" onCancel={() => {}} onSave={async () => {}} />);
  const name = screen.getByLabelText("Tenant name");
  fireEvent.change(name, { target: { value: "ab" } });
  const nameError = screen.getByText(/at least 3/i);
  expect(name).toHaveAttribute("aria-invalid", "true");
  expect(name.getAttribute("aria-describedby")).toContain(nameError.id);
  expect(nameError).toHaveAttribute("role", "alert");
});

test("an existing timezone alias remains selected and saves unchanged", async () => {
  const onSave = vi.fn().mockResolvedValue(undefined);
  render(<TenantEditForm tenantKey="acme_demo_000001" initialName="Acme" initialTimezone="US/Eastern" onCancel={() => {}} onSave={onSave} />);
  expect(screen.getByRole("combobox", { name: "Timezone" })).toHaveTextContent(/Eastern/);
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  await waitFor(() => expect(onSave).toHaveBeenCalledWith({ name: "Acme", timezone: "US/Eastern" }));
});

test("directory requires affirmative can_edit and hides edits without it", () => {
  const link = (href: string, children: React.ReactNode, label?: string) => <a href={href} aria-label={label}>{children}</a>;
  const { rerender } = render(<TenantDirectoryView title="Tenants" state="ready" query="" onQueryChange={() => {}} canCreate link={link}
    tenants={[{ key: "acme_demo_000001", name: "Acme", canEdit: true }]} />);
  expect(screen.getByRole("link", { name: "Acme" })).toHaveAttribute("href", "/t/acme_demo_000001/dashboard");
  expect(screen.getByRole("link", { name: "View Acme" })).toHaveTextContent("View");
  expect(screen.getByRole("link", { name: "Edit Acme" })).toHaveAttribute("href", "/tenants/acme_demo_000001/edit");
  rerender(<TenantDirectoryView title="Tenants" state="ready" query="" onQueryChange={() => {}} canCreate link={link}
    tenants={[{ key: "acme_demo_000001", name: "Acme", canEdit: false }]} />);
  expect(screen.queryByRole("link", { name: "Edit Acme" })).not.toBeInTheDocument();
  rerender(<TenantDirectoryView title="Tenants" state="ready" query="" onQueryChange={() => {}} canCreate link={link}
    tenants={[{ key: "acme_demo_000001", name: "Acme" }]} />);
  expect(screen.queryByRole("link", { name: "Edit Acme" })).not.toBeInTheDocument();
});

test("tenant settings can rotate and retire webhook keys without editing a flow or saving the form", async () => {
  const path = "/api/tenants/acme_demo_000001/webhook-signing-keys";
  const old = "whpk_" + "A".repeat(43) + "=";
  const fresh = "whpk_" + "B".repeat(42) + "A=";
  const fetchImpl = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === "PATCH") throw new Error("unexpected tenant save");
    if (input === path) return response({ version: 1, public_keys: [old] });
    if (input === path + "/rotate") return response({ version: 2, public_keys: [fresh, old] });
    if (input === path + "/retire-previous") return response({ version: 3, public_keys: [fresh] });
    return response(strictDetail());
  });
  editRoute({ session: { user: users[0], role: roles[0] }, fetchImpl });
  expect(await screen.findByLabelText("Tenant public key")).toHaveValue(old);
  fireEvent.click(screen.getByRole("button", { name: "Rotate tenant signing key" }));
  expect(fetchImpl).toHaveBeenCalledTimes(2);
  fireEvent.click(screen.getByRole("button", { name: "Confirm rotation" }));
  expect(await screen.findByLabelText("Previous public key")).toHaveValue(old);
  expect(screen.getByLabelText("Tenant public key")).toHaveValue(fresh);
  expect(fetchImpl).toHaveBeenCalledWith(path + "/rotate", expect.objectContaining({
    method: "POST", body: JSON.stringify({ version: 1 }), headers: expect.objectContaining({ "x-csrf-token": "csrf-token" }),
  }));
  fireEvent.click(screen.getByRole("button", { name: "Retire previous key" }));
  fireEvent.click(screen.getByRole("button", { name: "Confirm retirement" }));
  await waitFor(() => expect(screen.queryByLabelText("Previous public key")).toBeNull());
  expect(fetchImpl).toHaveBeenCalledWith(path + "/retire-previous", expect.objectContaining({
    method: "POST", body: JSON.stringify({ version: 2 }),
  }));
});

test("failed rotation keeps controls disabled while pending and reloads authoritative keys", async () => {
  const path = "/api/tenants/acme_demo_000001/webhook-signing-keys";
  const current = "whpk_" + "A".repeat(43) + "=";
  let finish!: (value: Response) => void;
  const pending = new Promise<Response>(resolve => { finish = resolve; });
  const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
    if (input === path) return response({ version: 1, public_keys: [current] });
    if (input === path + "/rotate") return pending;
    return response(strictDetail());
  });
  editRoute({ session: { user: users[0], role: roles[0] }, fetchImpl });
  fireEvent.click(await screen.findByRole("button", { name: "Rotate tenant signing key" }));
  fireEvent.click(screen.getByRole("button", { name: "Confirm rotation" }));
  expect(screen.getByRole("button", { name: "Updating…" })).toBeDisabled();
  finish(response({}, 503));
  fireEvent.click(await screen.findByRole("button", { name: "Reload keys" }));
  expect(await screen.findByLabelText("Tenant public key")).toHaveValue(current);
  expect(fetchImpl.mock.calls.filter(([url]) => url === path)).toHaveLength(2);
});
