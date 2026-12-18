import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { tenants } from "../authentication/fixtures";
import { CallsPageStory } from "../stories/ResourceStories";
import { NavigationJourney } from "./NavigationJourney";

const path = `/t/${tenants[0].key}/calls`;

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  window.history.replaceState({}, "", "/");
});

test.each(["empty", "unavailable"] as const)("the %s journey uses the call directory", state => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<NavigationJourney initialPath={path} state={state} />);
  const region = screen.getByRole("region", { name: "Call directory" });
  expect(within(region).getByText(state === "empty" ? "No calls yet" : "Calls unavailable")).toBeVisible();
  expect(screen.queryByRole("navigation", { name: "Breadcrumb" })).toBeNull();
});

test("calls for page two keep the selected flow, tenant and theme", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<NavigationJourney theme="light" initialPath={`${path}?flow_id=delivery-rescheduling-p2`} />);
  expect(screen.getByRole("combobox", { name: "Flow" })).toHaveTextContent("Delivery rescheduling · page 2");
  const calls = screen.getAllByRole("link", { name: /Open call/ });
  expect(calls).toHaveLength(5);
  const target = new URL(calls[0].getAttribute("href")!, location.href);
  expect(target.hash).toContain(tenants[0].key);
  expect(target.searchParams.get("args")).toContain("theme:light");
});

test("truncated flow suggestions use the Console notice and local picker", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<CallsPageStory scenario="truncated-options" theme="dark" />);
  expect(screen.getByText(/Showing the first 100 flows/)).toBeVisible();
  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  expect(screen.getByRole("option", { name: "Appointment reminders" })).toBeVisible();
});

test("changing the flow filter records the destination and Back restores the list", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<NavigationJourney initialPath={path} />);
  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(await screen.findByRole("option", { name: "Appointment reminders" }));
  expect(location.hash).toBe(`#${path}?flow_id=appointment-reminders`);
  expect(screen.getAllByRole("link", { name: /Open call/ })).toHaveLength(2);
  window.history.back();
  expect(await screen.findByText("All flows")).toBeVisible();
});

test("clearing a direct filter survives Forward and restores pagination", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<CallsPageStory scenario="filtered" theme="dark" />);
  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(screen.getByRole("option", { name: "All flows" }));
  expect(screen.getByText("1–9 of 27")).toBeVisible();
  window.history.back();
  expect(await screen.findByText("Appointment reminders", { selector: "button span" })).toBeVisible();
  window.history.forward();
  expect(await screen.findByText("All flows")).toBeVisible();
});

test("a direct search selection survives visiting Flows and returning", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<CallsPageStory scenario="long-content" theme="dark" />);
  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(await screen.findByRole("option", { name: "Appointment reminders" }));
  expect(screen.getByRole("combobox", { name: "Flow" })).toHaveTextContent("Appointment reminders");
  fireEvent.click(screen.getByRole("link", { name: "Flows" }));
  expect(screen.getByRole("region", { name: "Flow directory" })).toBeVisible();
  window.history.back();
  expect(await screen.findByRole("region", { name: "Call directory" })).toBeVisible();
  expect(screen.getByRole("combobox", { name: "Flow" })).toHaveTextContent("Appointment reminders");
});

test.each(["standalone", "journey"])("%s restores calls page two on Back after filtering", async host => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(host === "standalone" ? <CallsPageStory scenario="populated" theme="dark" />
    : <NavigationJourney initialPath={path} />);
  fireEvent.click(screen.getByRole("button", { name: "Next page" }));
  expect(screen.getByText("10–18 of 27")).toBeVisible();
  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(await screen.findByRole("option", { name: "Appointment reminders" }));
  expect(screen.getAllByRole("link", { name: /Open call/ })).toHaveLength(2);
  window.history.back();
  expect(await screen.findByText("10–18 of 27")).toBeVisible();
});
