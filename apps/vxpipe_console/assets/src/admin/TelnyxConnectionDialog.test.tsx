import { TelnyxConnectionModal } from "./TelnyxConnectionModal";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { TelnyxConnectionDialog } from "./TelnyxConnectionDialog";

afterEach(cleanup);
const base = {
  state: { provider: "telnyx" as const, status: "idle" as const },
  scope: { kind: "tenant" as const, tenantKey: "Acme123456789012", tenantName: "Acme" },
  connections: [{ provider: "telnyx" as const, source: "platform" as const, status: "connected" as const, savedFields: ["apiKey" as const, "publicKey" as const] }],
  platformConnections: [{ provider: "telnyx" as const, source: "platform" as const, status: "connected" as const }],
  platformApplicationId: "shared-app",
  webhookUrls: { platform: "https://calls.test/platform", tenant: "https://calls.test/Acme123456789012" },
  onClose: vi.fn(), onSubmit: vi.fn(), onUsePlatform: vi.fn(),
};

test("credential override clears the application and requires both keys and an application in one save", () => {
  const onSave = vi.fn();
  render(<TelnyxConnectionDialog {...base} onSave={onSave} />);
  fireEvent.click(screen.getByRole("button", { name: "Override credentials" }));
  expect(screen.getByLabelText("Voice API application ID")).toHaveValue("");
  expect(screen.getByDisplayValue(base.webhookUrls.tenant)).toBeVisible();
  expect(screen.queryByRole("button", { name: "Use platform default for voice application" })).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(onSave).not.toHaveBeenCalled();
  fireEvent.change(screen.getByLabelText("Voice API application ID"), { target: { value: "acme-app" } });
  fireEvent.change(screen.getByLabelText("API key"), { target: { value: "synthetic-key" } });
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(onSave).not.toHaveBeenCalled();
  fireEvent.change(screen.getByLabelText("Public key"), { target: { value: "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=" } });
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(onSave).toHaveBeenCalledWith({ application_id: "acme-app", credentials: {
    api_key: "synthetic-key", public_key: "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=",
  } });
});

test("application-only override uses a tenant URL and leaves credentials untouched", () => {
  const onSave = vi.fn();
  render(<TelnyxConnectionDialog {...base} onSave={onSave} />);
  fireEvent.click(screen.getByRole("button", { name: "Override voice application" }));
  fireEvent.change(screen.getByLabelText("Voice API application ID"), { target: { value: "acme-app" } });
  expect(screen.getByDisplayValue(base.webhookUrls.tenant)).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(onSave).toHaveBeenCalledWith({ application_id: "acme-app" });
});

test("editing saved tenant credentials retains the app and omits unchanged masked keys", () => {
  const onSave = vi.fn();
  render(<TelnyxConnectionDialog {...base} applicationId="acme-app"
    connections={[{ ...base.connections[0], source: "tenant" }]} onSave={onSave} />);
  fireEvent.click(screen.getByRole("button", { name: "Edit credentials" }));
  expect(screen.getByLabelText("Voice API application ID")).toHaveValue("acme-app");
  fireEvent.change(screen.getByLabelText("Public key"), { target: { value: "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=" } });
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(onSave).toHaveBeenCalledWith({ application_id: "acme-app", credentials: {
    public_key: "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=",
  } });
});

test("reset credentials keeps the app; resetting both restores the platform URL", () => {
  const onSave = vi.fn();
  render(<TelnyxConnectionDialog {...base} applicationId="acme-app"
    connections={[{ ...base.connections[0], source: "tenant" }]} onSave={onSave} />);
  fireEvent.click(screen.getByRole("button", { name: "Use platform default for credentials" }));
  expect(screen.getByLabelText("Voice API application ID")).toHaveValue("acme-app");
  fireEvent.click(screen.getByRole("button", { name: "Use platform default for voice application" }));
  expect(screen.getByDisplayValue(base.webhookUrls.platform)).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(onSave).toHaveBeenCalledWith({ application_id: null, credentials: null });
});

test("Cancel discards the draft without invoking save", () => {
  const onSave = vi.fn();
  render(<TelnyxConnectionDialog {...base} onSave={onSave} />);
  fireEvent.click(screen.getByRole("button", { name: "Override credentials" }));
  fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  expect(onSave).not.toHaveBeenCalled();
  expect(base.onClose).toHaveBeenCalled();
});


test("credential-only writers can reset credentials while the application stays read-only", () => {
  const onSave = vi.fn();
  render(<TelnyxConnectionDialog {...base} applicationId="acme-app"
    connections={[{ ...base.connections[0], source: "tenant" }]}
    canEditCredentials canEditApplication={false} onSave={onSave} />);
  expect(screen.getByLabelText("Voice API application ID")).toHaveAttribute("readonly");
  expect(screen.queryByRole("button", { name: "Edit credentials" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Use platform default for credentials" }));
  expect(screen.queryByRole("button", { name: "Use platform default for voice application" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(onSave).toHaveBeenCalledWith({ credentials: null });
});

test("shows saved hints and tests the owned credential in read mode and with blank edits", async () => {
  const onTest = vi.fn(async () => ({ status: "valid" as const }));
  const onSave = vi.fn();
  const onClose = vi.fn();
  render(<TelnyxConnectionDialog {...base} applicationId="acme-app" onClose={onClose} onSave={onSave} onTest={onTest}
    connections={[{ ...base.connections[0], source: "tenant", credentialId: "owned-id", secretHints: { apiKey: "4321" } }]} />);

  expect(screen.getByText("••••4321")).toBeVisible();
  expect(screen.queryByText(/Connected|Last verified|Reconnect/)).not.toBeInTheDocument();
  expect(screen.queryByRole("img", { name: /^Saved / })).not.toBeInTheDocument();
  const edit = screen.getByRole("button", { name: "Edit credentials" });
  expect(edit).toHaveFocus();
  fireEvent.click(screen.getByRole("button", { name: "Test credentials" }));
  expect(await screen.findByText("Credentials tested successfully.")).toBeVisible();
  expect(onTest).toHaveBeenLastCalledWith({ provider: "telnyx", values: {} }, { credentialId: "owned-id" });

  fireEvent.click(edit);
  expect(screen.getByLabelText("API key")).toHaveFocus();
  fireEvent.click(screen.getByRole("button", { name: "Test credentials" }));
  expect(await screen.findByText("Credentials tested successfully.")).toBeVisible();
  expect(onTest).toHaveBeenCalledTimes(2);
  expect(onTest).toHaveBeenLastCalledWith({ provider: "telnyx", values: {} }, { credentialId: "owned-id" });

  fireEvent.click(screen.getByRole("button", { name: "Keep saved" }));
  expect(screen.getByRole("button", { name: "Edit credentials" })).toHaveFocus();
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(onClose).toHaveBeenCalledOnce();
  expect(onSave).not.toHaveBeenCalled();
});

test("application-only writers cannot test saved credentials", () => {
  render(<TelnyxConnectionDialog {...base} applicationId="acme-app"
    connections={[{ ...base.connections[0], source: "tenant", credentialId: "owned-id" }]}
    canEditCredentials={false} onSave={vi.fn()} onTest={vi.fn()} />);
  expect(screen.queryByRole("button", { name: "Test credentials" })).not.toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Close dialog" })).toHaveFocus();
});

test("an unchanged saved connection with no application closes without a request", () => {
  const onClose = vi.fn();
  const onSave = vi.fn();
  render(<TelnyxConnectionDialog {...base} applicationExists={false}
    connections={[{ ...base.connections[0], source: "tenant", credentialId: "owned-id" }]}
    onSave={onSave} onClose={onClose} />);
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(onClose).toHaveBeenCalledOnce();
  expect(onSave).not.toHaveBeenCalled();
});

test("an unsupported Telnyx test leaves a disabled Test button with a tooltip", async () => {
  const onTest = vi.fn(async () => ({ status: "unsupported" as const, message: "unsupported" }));
  render(<TelnyxConnectionDialog {...base} applicationId="acme-app" onSave={vi.fn()} onTest={onTest}
    connections={[{ ...base.connections[0], source: "tenant", credentialId: "owned-id" }]} />);
  fireEvent.click(screen.getByRole("button", { name: "Test credentials" }));
  await vi.waitFor(() => expect(screen.getByRole("button", { name: "Test credentials" })).toHaveAttribute("aria-disabled", "true"));
  const testButton = screen.getByRole("button", { name: "Test credentials" });
  expect(screen.queryByText(/can't be tested|first call/)).not.toBeInTheDocument();
  fireEvent.focus(testButton);
  expect(await screen.findByRole("tooltip")).toHaveTextContent("Testing credentials is not supported for this integration.");
  fireEvent.click(testButton);
  expect(onTest).toHaveBeenCalledOnce();
});

test("tenant SIP credentials use the scoped API and the list never shows a password", async () => {
  const settings = { platform_application_id: null, applications: [], webhook_urls: base.webhookUrls,
    credential: { provider: "telnyx", name: "telnyx", source: "tenant", status: "connected", platform_available: false, saved_fields: ["api_key", "public_key"] } };
  const fetchImpl = vi.fn().mockResolvedValueOnce(Response.json(settings)).mockResolvedValueOnce(Response.json({
    ...settings, sip_credentials: [{ id: "11111111-1234-4321-8000-098765432100", username: "demoSupport", flows: 0 }],
  }));
  render(<TelnyxConnectionModal scope={base.scope} csrfToken="test" fetchImpl={fetchImpl} onClose={vi.fn()} onSaved={vi.fn()} onSessionExpired={vi.fn()} />);
  fireEvent.mouseDown(await screen.findByRole("tab", { name: "SIP credentials" }), { button: 0 });
  fireEvent.click(screen.getByRole("button", { name: "Add credentials" }));
  fireEvent.change(screen.getByLabelText("SIP username"), { target: { value: "demoSupport" } });
  fireEvent.change(screen.getByLabelText("SIP password"), { target: { value: "fixture-password" } });
  fireEvent.click(screen.getByRole("button", { name: "Save credentials" }));
  expect(await screen.findByText("demoSupport")).toBeVisible();
  expect(screen.getByText("(unused)")).toBeVisible();
  expect(document.body.innerHTML).not.toContain("fixture-password");
  expect(fetchImpl.mock.calls[1][0]).toBe("/api/tenants/Acme123456789012/telnyx-connection");
  expect(JSON.parse(fetchImpl.mock.calls[1][1].body)).toEqual({ sip_credentials: { username: "demoSupport", password: "fixture-password" } });
});

test("an unreadable unused login can be removed without exposing edit controls", async () => {
  const settings = { platform_application_id: null, applications: [], webhook_urls: base.webhookUrls,
    credential: { provider: "telnyx", name: "telnyx", source: "tenant", status: "connected", platform_available: false, saved_fields: ["api_key", "public_key"] } };
  const id = "11111111-1234-4321-8000-098765432100";
  const fetchImpl = vi.fn().mockResolvedValueOnce(Response.json({ ...settings, sip_credentials: [{ id, username: null, flows: 0 }] }))
    .mockResolvedValueOnce(Response.json(settings));
  render(<TelnyxConnectionModal scope={base.scope} csrfToken="test" fetchImpl={fetchImpl} onClose={vi.fn()} onSaved={vi.fn()} onSessionExpired={vi.fn()} />);
  fireEvent.mouseDown(await screen.findByRole("tab", { name: "SIP credentials" }), { button: 0 });
  expect(screen.queryByRole("button", { name: /Edit/ })).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: /Remove unavailable login/i }));
  fireEvent.click(screen.getByRole("button", { name: "Remove credentials" }));
  expect(await screen.findByText(/No SIP logins yet/)).toBeVisible();
  expect(JSON.parse(fetchImpl.mock.calls[1][1].body)).toEqual({ sip_credentials: { id, remove: true } });
});
