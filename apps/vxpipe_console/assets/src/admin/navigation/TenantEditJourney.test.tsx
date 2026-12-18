import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { NavigationJourney } from "./NavigationJourney";

afterEach(cleanup);

test("retiring the previous signing key in tenant settings keeps the rotated key", async () => {
  render(<NavigationJourney initialPath="/tenants/acme_demo_000001/edit" />);
  const original = (await screen.findByLabelText<HTMLInputElement>("Tenant public key")).value;
  fireEvent.click(screen.getByRole("button", { name: "Rotate tenant signing key" }));
  fireEvent.click(screen.getByRole("button", { name: "Confirm rotation" }));
  expect(await screen.findByLabelText("Previous public key")).toHaveValue(original);
  const rotated = screen.getByLabelText<HTMLInputElement>("Tenant public key").value;
  expect(rotated).not.toBe(original);
  fireEvent.click(screen.getByRole("button", { name: "Retire previous key" }));
  fireEvent.click(screen.getByRole("button", { name: "Confirm retirement" }));
  await waitFor(() => expect(screen.queryByLabelText("Previous public key")).toBeNull());
  expect(screen.getByLabelText("Tenant public key")).toHaveValue(rotated);
});

test.each([
  ["/tenants/new", "member", "ready", "Your role does not allow tenant creation."],
  ["/tenants/acme_demo_000001/edit", "member", "ready", "Your role does not allow tenant editing."],
  ["/tenants/acme_demo_000001/edit", "all", "unavailable", "This tenant could not be loaded."],
] as const)("tenant form at %s offers the same directory exit for %s", (initialPath, persona, tenantEditOutcome, message) => {
  render(<NavigationJourney initialPath={initialPath} persona={persona} tenantEditOutcome={tenantEditOutcome} />);
  expect(screen.getByText(message)).toBeVisible();
  expect(screen.getByRole("link", { name: "Back to tenants" })).toHaveAttribute("href", "#/tenants");
});

test("tenant metadata access alone does not grant signing controls", () => {
  render(<NavigationJourney initialPath="/tenants/acme_demo_000001/edit" identity={{ directoryAccess: true,
    role: { id: "creator", name: "Creator", kind: null, grants: [{ permission: "tenants.write", scope: "installation" }] },
    user: { id: "creator", email: "creator@example.test", enabled: true, roleId: "creator", memberships: [] },
  }} />);
  expect(screen.getByLabelText("Tenant name")).toBeVisible();
  expect(screen.queryByRole("region", { name: "Webhook signing" })).toBeNull();
});

test.each(["pending", "error"] as const)("the signing panel supports rotation outcome %s", webhookOutcome => {
  render(<NavigationJourney initialPath="/tenants/acme_demo_000001/edit" webhookOutcome={webhookOutcome} />);
  fireEvent.click(screen.getByRole("button", { name: "Rotate tenant signing key" }));
  fireEvent.click(screen.getByRole("button", { name: "Confirm rotation" }));
  if (webhookOutcome === "pending") {
    expect(screen.getByRole("button", { name: "Updating…" })).toBeDisabled();
  } else {
    fireEvent.click(screen.getByRole("button", { name: "Reload keys" }));
    expect(screen.getByRole("button", { name: "Rotate tenant signing key" })).toBeVisible();
  }
});
