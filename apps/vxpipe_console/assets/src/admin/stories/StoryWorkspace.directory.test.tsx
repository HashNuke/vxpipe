import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { roles, users } from "../authentication/fixtures";
import { StoryWorkspace } from "./StoryWorkspace";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  window.history.replaceState(null, "", "/");
});

test.each([
  { grants: [{ permission: "users.read", scope: "installation" as const }], heading: "No tenant access", searchable: false },
  { grants: [{ permission: "tenants.read", scope: "installation" as const }], heading: "No tenants yet", searchable: true },
  { grants: [], heading: "No tenant access", searchable: false },
  { grants: roles[3].grants, heading: "No tenants yet", searchable: true },
])("Back to tenants shows $heading for an unassigned member", ({ grants, heading, searchable }) => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<StoryWorkspace path="/account" user={users[7]} role={{ ...roles[3], grants }}>Account</StoryWorkspace>);
  fireEvent.click(screen.getByRole("link", { name: "Back to tenants" }));
  expect(screen.getByText(heading)).toBeVisible();
  expect(Boolean(screen.queryByLabelText("Find a tenant"))).toBe(searchable);
});
