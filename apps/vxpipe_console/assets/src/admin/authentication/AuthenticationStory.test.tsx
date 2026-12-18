import { NavigationJourney } from "../navigation/NavigationJourney";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { describe, afterEach, expect, test, vi } from "vitest";
import { AuthenticationStory } from "../stories/AuthenticationStory";
import { roles, users } from "./fixtures";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  window.history.replaceState({}, "", "/");
});

describe.each([AuthenticationStory, NavigationJourney])("%s", (Host) => {
  test.each([
    [`/users/${users[4].id}`, "Back to users", "/users"],
    [`/users/${users[4].id}/reset-password`, "Back to user", `/users/${users[4].id}`],
    [`/roles/${roles[2].id}`, "Back to roles", "/roles"],
  ])("%s uses the Console return link in the story shell", (initialPath, name, destination) => {
    vi.stubGlobal("scrollTo", vi.fn());
    render(<Host initialPath={initialPath} />);
    const link = screen.getByRole("link", { name });
    expect(screen.queryByRole("navigation", { name: "Breadcrumb" })).toBeNull();
    expect(link.getAttribute("href")).toBe(`?id=vxpipe-console-users-management-journey--superadmin&viewMode=story&args=actor:superadmin;theme:dark#${destination}`);
    const modified = new MouseEvent("click", { bubbles: true, cancelable: true, ctrlKey: true });
    window.addEventListener("click", (event) => {
      expect(event.defaultPrevented).toBe(false);
      event.preventDefault();
    }, { once: true });
    link.dispatchEvent(modified);
    fireEvent.click(link);
    expect(window.location.hash).toBe(`#${destination}`);
    const heading = destination === "/users" ? "Users" : destination === "/roles" ? "Roles" : "User details";
    expect(screen.getByRole("heading", { name: heading })).toBeVisible();
  });
});

test("returning to the original role restores the saved tenant assignments", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory initialPath={`/users/${users[4].id}`} />);
  const select = screen.getByRole("combobox", { name: "Role" });
  expect(screen.getByRole("button", { name: "Remove Acme" })).toBeVisible();
  fireEvent.change(select, { target: { value: roles[2].id } });
  expect(screen.queryByRole("button", { name: "Remove Acme" })).toBeNull();
  fireEvent.change(select, { target: { value: users[4].roleId } });
  expect(screen.getByRole("button", { name: "Remove Acme" })).toBeVisible();
});
