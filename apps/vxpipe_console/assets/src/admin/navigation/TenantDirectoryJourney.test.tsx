import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { roles, users } from "../authentication/fixtures";
import { NavigationJourney } from "./NavigationJourney";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

test.each(["none", "platform-reader"] as const)("%s has no tenant directory access", persona => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<NavigationJourney initialPath="/" persona={persona} />);
  expect(screen.getByText("No tenant access")).toBeVisible();
  expect(screen.queryByLabelText("Find a tenant")).toBeNull();
});

test("a tenant permission with no assignments still allows searching an empty directory", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<NavigationJourney initialPath="/" identity={{ directoryAccess: true, role: roles[3], user: users[7] }} />);
  expect(screen.getByText("No tenants yet")).toBeVisible();
  expect(screen.getByLabelText("Find a tenant")).toBeVisible();
});

test.each(["/platform/services", "/api-keys"])("denied navigation at %s uses the production retry action", initialPath => {
  render(<NavigationJourney initialPath={initialPath} persona="none" />);
  expect(screen.getByText("Your current role does not allow this page.")).toBeVisible();
  expect(screen.getByRole("button", { name: "Try again" })).toBeVisible();
});

test("failed tenant setup offers production retry", () => {
  render(<NavigationJourney initialPath="/getting-started" persona="none" />);
  expect(screen.getByRole("button", { name: "Retry setup" })).toBeVisible();
});

test("unknown tenant returns to the available landing page", async () => {
  render(<NavigationJourney initialPath="/t/missing/dashboard" persona="none" />);
  expect(await screen.findByText("No tenant access")).toBeVisible();
});

test("an owner with an empty installation starts guided Demo setup", async () => {
  render(<NavigationJourney initialPath="/tenants" initialTenants={[]} />);
  expect(await screen.findByRole("heading", { name: "We created a demo tenant" })).toBeVisible();
  expect(screen.getByRole("heading", { name: "Connect your services" })).toBeVisible();
});

test("creating a named tenant opens setup for that tenant without introducing Demo", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<NavigationJourney initialPath="/tenants/new" />);
  fireEvent.change(screen.getByLabelText("Give your tenant a name"), { target: { value: "Support" } });
  fireEvent.click(screen.getByRole("button", { name: "Create tenant" }));
  expect(await screen.findByRole("heading", { name: "Support is ready" })).toBeVisible();
  expect(screen.getByRole("heading", { name: "Connect your services" })).toBeVisible();
  expect(screen.queryByText("Demo tenant")).toBeNull();
});
