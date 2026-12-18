import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { tenants } from "../authentication/fixtures";
import { FlowsPageStory } from "../stories/ResourceStories";
import { NavigationJourney } from "./NavigationJourney";

const workspace = `/t/${tenants[0].key}`;

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  window.history.replaceState({}, "", "/");
});

test.each(["empty", "unavailable"] as const)("the %s journey renders Console's flow directory", state => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<NavigationJourney initialPath={`${workspace}/flows`} state={state} />);
  const region = screen.getByRole("region", { name: "Flow directory" });
  expect(within(region).getByText(state === "empty" ? "No flows yet" : "Flows unavailable")).toBeVisible();
  expect(screen.queryByRole("navigation", { name: "Breadcrumb" })).toBeNull();
});

test("read-only flow rows navigate to calls in the selected tenant", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<NavigationJourney initialPath={`${workspace}/flows`} persona="member" />);
  expect(screen.queryByRole("link", { name: "New flow" })).toBeNull();
  fireEvent.click(screen.getByRole("link", { name: /View 5 calls for Delivery rescheduling/ }));
  expect(location.hash).toBe(`#${workspace}/calls?flow_id=delivery-rescheduling`);
});

test("direct flow stories use the production page header", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<FlowsPageStory scenario="populated" theme="light" />);
  expect(screen.getByRole("link", { name: "New flow" })).toHaveAttribute("href", expect.stringContaining("vxpipe-console-flow-editor-page--new-flow"));
  expect(screen.queryByRole("navigation", { name: "Breadcrumb" })).toBeNull();
});

test.each(["standalone", "journey"])("%s restores the flow directory on Back and filtered calls on Forward", async host => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(host === "standalone"
    ? <FlowsPageStory scenario="populated" theme="dark" />
    : <NavigationJourney initialPath={`${workspace}/flows`} />);
  fireEvent.click(screen.getByRole("link", { name: /View 5 calls for Delivery rescheduling/ }));
  const target = location.hash;
  expect(screen.getByRole("heading", { name: "Calls" })).toBeVisible();
  window.history.back();
  expect(await screen.findByRole("region", { name: "Flow directory" })).toBeVisible();
  window.history.forward();
  expect(await screen.findByRole("heading", { name: "Calls" })).toBeVisible();
  expect(location.hash).toBe(target);
  expect(screen.getByRole("combobox", { name: "Flow" })).toHaveTextContent("Delivery rescheduling");
});

test("Back from calls restores the selected flow directory page", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<FlowsPageStory scenario="paginated" theme="dark" />);
  fireEvent.click(screen.getByRole("button", { name: "Next page" }));
  fireEvent.click(screen.getByRole("link", { name: /View 5 calls for Delivery rescheduling · page 2/ }));
  window.history.back();
  expect(await screen.findByRole("region", { name: "Flow directory" })).toBeVisible();
  expect(screen.getByText("Delivery rescheduling · page 2")).toBeVisible();
});
