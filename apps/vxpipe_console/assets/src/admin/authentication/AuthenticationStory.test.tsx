import { NavigationJourney } from "../navigation/NavigationJourney";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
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

test("returning to the original role restores the saved tenant assignments", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory initialPath={`/users/${users[4].id}`} />);
  const select = screen.getByRole("combobox", { name: "Role" });
  expect(await screen.findByRole("button", { name: "Remove Acme" })).toBeVisible();
  fireEvent.change(select, { target: { value: roles[2].id } });
  await waitFor(() => expect(screen.getByRole("button", { name: "Save changes" })).toBeEnabled());
  expect(screen.queryByRole("button", { name: "Remove Acme" })).toBeNull();
  fireEvent.change(select, { target: { value: users[4].roleId } });
  expect(await screen.findByRole("button", { name: "Remove Acme" })).toBeVisible();
});

test("an administrator cannot reset a protected account", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory actor="admin" initialPath={`/users/${users[0].id}/reset-password`} />);
  expect(screen.getByText("Your role cannot reset this account's password.")).toBeVisible();
  expect(screen.queryByLabelText("New password")).toBeNull();
});

test("the reset journey shows the Console confirmation on the form", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory initialPath={`/users/${users[4].id}/reset-password`} />);
  for (const label of ["New password", "Confirm password"]) {
    fireEvent.change(screen.getByLabelText(label), { target: { value: "an example passphrase" } });
  }
  fireEvent.click(screen.getByRole("button", { name: "Set password" }));
  expect(await screen.findByText("Password updated. The user can sign in with the new password.")).toBeVisible();
  expect(screen.getByLabelText("New password")).toHaveValue("");
});

test("creating a role opens its Console details without a fixture notice", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory initialPath="/roles/new" />);
  fireEvent.change(screen.getByLabelText("Role name"), { target: { value: "Night operator" } });
  fireEvent.click(screen.getByRole("button", { name: "Create role" }));
  expect(await screen.findByRole("heading", { name: "Night operator" })).toBeVisible();
  expect(screen.queryByText(/Role created/)).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Delete role" }));
  fireEvent.click(screen.getByRole("button", { name: "Confirm delete" }));
  expect(await screen.findByRole("heading", { name: "Roles" })).toBeVisible();
  expect(screen.queryByText("Role deleted.")).toBeNull();
});

test.each(["loading", "unavailable"] as const)("the %s directory withholds filters and actions until ready", state => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory initialPath="/users" state={state} />);
  expect(screen.getByText(state === "loading" ? "Loading users…" : "Users unavailable")).toBeVisible();
  expect(screen.queryByRole("searchbox")).toBeNull();
  expect(screen.queryByRole("button", { name: "Create user" })).toBeNull();
});

test("filtered user links keep the story destination and open the correct account", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory initialPath="/users" />);
  fireEvent.change(screen.getByRole("searchbox"), { target: { value: users[7].email } });
  expect(screen.queryByRole("link", { name: users[0].email })).toBeNull();
  const link = screen.getByRole("link", { name: users[7].email });
  expect(link.getAttribute("href")).toContain(`#/users/${users[7].id}`);
  fireEvent.click(link);
  expect(screen.getByRole("heading", { name: "User details" })).toBeVisible();
});

test.each(["/roles", "/roles/new", "/users/new", `/roles/${roles[2].id}`, `/users/${users[0].id}`])(
  "a member gets the Console denial at %s without editor controls", initialPath => {
    vi.stubGlobal("scrollTo", vi.fn());
    render(<AuthenticationStory actor="member" initialPath={initialPath} />);
    expect(screen.getByRole("heading", { name: "Access unavailable" })).toBeVisible();
    expect(screen.getByText("Your current role does not allow this page.")).toBeVisible();
    fireEvent.click(screen.getByRole("button", { name: "Try again" }));
    expect(screen.getByRole("heading", { name: "Access unavailable" })).toBeVisible();
    expect(screen.queryByRole("textbox")).toBeNull();
  },
);

test.each(["loading", "unavailable"] as const)("the %s role directory hides role actions", state => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory initialPath="/roles" state={state} />);
  expect(screen.getByText(state === "loading" ? "Loading roles…" : "Roles unavailable")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Create role" })).toBeNull();
});

test("role links and page totals keep the selected actor and theme", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory initialPath="/roles" actor="admin" theme="light" />);
  expect(screen.getByRole("navigation", { name: "Role pagination" })).toHaveTextContent(`${roles.length} roles · Page 1 of 1`);
  const link = screen.getByRole("link", { name: /Tenant Manager/ });
  expect(link.getAttribute("href")).toContain(`args=actor:admin;theme:light#/roles/${roles[2].id}`);
  fireEvent.click(link);
  expect(screen.getByRole("heading", { name: "Tenant Manager" })).toBeVisible();
});

test("the management journey resolves a paginated roles hash", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  history.replaceState({}, "", "#/roles?page=2");
  render(<AuthenticationStory />);
  expect(screen.getByRole("navigation", { name: "Role pagination" })).toHaveTextContent("Page 1 of 1");
});

test("browser Back and Forward restore a standalone role directory and editor", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory initialPath="/roles" followLocation={false} />);
  fireEvent.click(screen.getByRole("link", { name: /Tenant Manager/ }));
  expect(screen.getByRole("heading", { name: "Tenant Manager" })).toBeVisible();
  history.back();
  expect(await screen.findByRole("heading", { name: "Roles" })).toBeVisible();
  history.forward();
  expect(await screen.findByRole("heading", { name: "Tenant Manager" })).toBeVisible();
});

describe.each([AuthenticationStory, NavigationJourney])("%s authentication", Host => {
  test("setup uses the production frame and a stable example URL", () => {
    vi.stubGlobal("scrollTo", vi.fn());
    render(<Host initialPath="/auth/setup" />);
    expect(screen.getByRole("banner")).toHaveTextContent("Vxpipe");
    expect(screen.getByLabelText("Installation URL")).toHaveValue("https://calls.example.test");
    fireEvent.click(screen.getByRole("button", { name: /Continue/ }));
    expect(screen.getByLabelText("Email")).toBeVisible();
  });

  test("login withholds credentials until setup status is ready", () => {
    vi.stubGlobal("scrollTo", vi.fn());
    render(<Host initialPath="/auth/login" state="loading" />);
    expect(screen.getByRole("status")).toHaveTextContent("Loading…");
    expect(screen.queryByLabelText("Password")).toBeNull();
  });
});

test.each([AuthenticationStory, NavigationJourney])("login recovery opens the themed recovery example", Host => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<Host initialPath="/auth/login" theme="light" />);
  const link = screen.getByRole("link", { name: "use local recovery" });
  const url = new URL(link.getAttribute("href")!, location.href);
  expect(url.searchParams.get("id")).toBe("vxpipe-console-authentication-sign-in--recovery");
  expect(url.searchParams.get("args")).toBe("theme:light");
});

test.each([AuthenticationStory, NavigationJourney])("logout does not carry a directory loading state into login", Host => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<Host initialPath={Host === AuthenticationStory ? "/users" : "/tenants"} state="loading" />);
  fireEvent.click(screen.getByRole("button", { name: "Logout" }));
  expect(screen.getByLabelText("Password")).toBeEnabled();
});

describe.each([AuthenticationStory, NavigationJourney])("%s account", Host => {
  test.each(["loading", "unavailable"] as const)("the %s account hides credentials", state => {
    vi.stubGlobal("scrollTo", vi.fn());
    render(<Host initialPath="/account" state={state} />);
    expect(screen.getByText(state === "loading" ? "Loading account…" : "Account unavailable")).toBeVisible();
    expect(screen.queryByLabelText("Current password")).toBeNull();
  });

  test("a password change explains session revocation on the login page", async () => {
    vi.stubGlobal("scrollTo", vi.fn());
    render(<Host initialPath="/account" />);
    fireEvent.click(screen.getByRole("checkbox", { name: "Change password" }));
    for (const label of ["Current password", "New password", "Confirm password"]) {
      fireEvent.change(screen.getByLabelText(label), { target: { value: label === "Current password" ? "old example" : "another example passphrase" } });
    }
    fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
    expect(await screen.findByText(/sessions were signed out/i)).toBeVisible();
    expect(location.hash).toBe("#/auth/login");
    expect(screen.getByLabelText("Password")).toHaveValue("");
  });
});

test.each([AuthenticationStory, NavigationJourney])("a loading directory does not block account navigation", Host => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<Host initialPath={Host === AuthenticationStory ? "/users" : "/tenants"} state="loading" />);
  if (Host === NavigationJourney) fireEvent.click(screen.getByRole("link", { name: "Settings" }));
  fireEvent.click(screen.getByRole("link", { name: "Your account" }));
  expect(screen.getByLabelText("Current password")).toBeVisible();
});

test("signing back in after a password change clears the old tenant selection", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<NavigationJourney initialPath="/t/acme_demo_000001/dashboard" />);
  fireEvent.click(screen.getByRole("link", { name: "Settings" }));
  fireEvent.click(screen.getByRole("link", { name: "Your account" }));
  fireEvent.click(screen.getByRole("checkbox", { name: "Change password" }));
  for (const label of ["Current password", "New password", "Confirm password"]) {
    fireEvent.change(screen.getByLabelText(label), { target: { value: label === "Current password" ? "old example" : "another example passphrase" } });
  }
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  fireEvent.change(await screen.findByLabelText("Email"), { target: { value: users[0].email } });
  fireEvent.change(screen.getByLabelText("Password"), { target: { value: "another example passphrase" } });
  fireEvent.click(screen.getByRole("button", { name: "Sign in" }));
  expect(await screen.findByRole("heading", { name: "Tenants" })).toBeVisible();
  expect(screen.queryByRole("navigation", { name: "Tenant" })).toBeNull();
});

test("creating a user goes directly to details without sharing instructions", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AuthenticationStory initialPath="/users/new" />);
  fireEvent.change(screen.getByLabelText("Email"), { target: { value: "fixture@example.test" } });
  for (const label of ["Password", "Confirm password"]) {
    fireEvent.change(screen.getByLabelText(label), { target: { value: "synthetic input for testing" } });
  }
  const submit = screen.getByRole("button", { name: "Create user" });
  await waitFor(() => expect(submit).toBeEnabled());
  fireEvent.click(submit);
  expect(await screen.findByRole("heading", { name: "User details" })).toBeVisible();
  expect(screen.queryByText(/Share their chosen password/)).toBeNull();
});

test.each([AuthenticationStory, NavigationJourney])("the embedded user editor has only the workspace shell", Host => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<Host initialPath="/users/new" />);
  expect(screen.getByRole("heading", { name: "Create user" })).toBeVisible();
  expect(screen.getAllByRole("banner")).toHaveLength(1);
});
