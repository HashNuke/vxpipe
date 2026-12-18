import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { adminStoryRoute } from "../adminStoryRoute";
import { tenants } from "../authentication/fixtures";
import { NavigationJourney } from "./NavigationJourney";

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  window.history.replaceState({}, "", "/");
});

const dashboard = `/t/${tenants[0].key}/dashboard`;

test("the dashboard journey uses the Console empty state and keeps the calls destination", () => {
  render(<NavigationJourney initialPath={dashboard} state="empty" />);
  const calls = within(screen.getByRole("region", { name: "Recent calls" }));
  expect(calls.getByText("No calls yet")).toBeVisible();
  expect(calls.getByRole("link", { name: "View all calls" })).toHaveAttribute("href", `#/t/${tenants[0].key}/calls`);
});

test("a failed dashboard does not present an available call list", () => {
  render(<NavigationJourney initialPath={dashboard} state="unavailable" />);
  expect(screen.getByRole("alert")).toHaveTextContent("Dashboard unavailable");
  expect(screen.queryByText("View all calls")).not.toBeInTheDocument();
});

test("dashboard links keep the story route and the call details destination", () => {
  render(<NavigationJourney initialPath={dashboard} />);
  const calls = within(screen.getByRole("region", { name: "Recent calls" }));
  const links = calls.getAllByRole("link", { name: /Open call/ });
  expect(links).toHaveLength(5);
  for (const link of links) {
    const target = new URL(link.getAttribute("href")!, window.location.href);
    expect(target.searchParams.get("id")).toBe("vxpipe-console-calls-history--ended");
    expect(adminStoryRoute(target.hash)).toEqual({
      page: "call-details",
      tenantKey: tenants[0].key,
      callId: link.closest("li")?.querySelector("code")?.textContent,
    });
  }
});

test("a service-only member sees the dashboard without call information", () => {
  render(<NavigationJourney initialPath={dashboard} persona="service-reader" />);
  expect(screen.getByRole("heading", { name: "Dashboard" })).toBeVisible();
  expect(screen.queryByText("Recent calls")).not.toBeInTheDocument();
  expect(screen.queryByRole("link", { name: /Open call/ })).not.toBeInTheDocument();
});

test("partial failure preserves the calls destination without showing an empty list", () => {
  render(<NavigationJourney initialPath={dashboard} recentCallsUnavailable />);
  expect(screen.getByRole("alert")).toHaveTextContent("Recent calls unavailable");
  expect(screen.getByRole("link", { name: "View all calls" })).toBeVisible();
  expect(screen.queryByText("No calls yet")).not.toBeInTheDocument();
});

test("the loading dashboard marks its content busy without calls", () => {
  render(<NavigationJourney initialPath={dashboard} state="loading" />);
  expect(screen.getByRole("main")).toHaveAttribute("aria-busy", "true");
  expect(screen.queryByText("View all calls")).not.toBeInTheDocument();
});

test("Back from the calls list restores a directly opened dashboard", async () => {
  vi.spyOn(window, "scrollTo").mockImplementation(() => {});
  render(<NavigationJourney initialPath={dashboard} />);
  const recent = () => screen.getAllByRole("link", { name: /Open call/ }).map(link => link.getAttribute("href"));
  const before = recent();
  fireEvent.click(screen.getByRole("link", { name: "View all calls" }));
  expect(screen.getByRole("heading", { name: "Calls" })).toBeVisible();
  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(await screen.findByRole("option", { name: "Appointment reminders" }));
  expect(screen.getByRole("combobox", { name: "Flow" })).toHaveTextContent("Appointment reminders");
  window.history.back();
  expect(await screen.findByText("All flows")).toBeVisible();
  window.history.back();
  expect(await screen.findByRole("heading", { name: "Dashboard" })).toBeVisible();
  expect(recent()).toEqual(before);
});
