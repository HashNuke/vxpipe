import { CallDetailsStory } from "../CallDetailsStory";
import { callContext } from "../callFixtures";
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { tenants } from "../authentication/fixtures";
import { CallsPageStory, FlowsPageStory } from "../stories/ResourceStories";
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

test.each(["populated", "paginated"] as const)("%s links resolve to the displayed calls across all three pages", scenario => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<CallsPageStory scenario={scenario} theme="dark" />);
  const seen = new Set<string>();
  for (const page of [1, 2, 3]) {
    const links = screen.getAllByRole("link", { name: /Open call/ });
    for (const link of links) {
      const id = link.getAttribute("href")!.split("/").at(-1)!;
      const context = callContext(id);
      expect(context?.call.id).toBe(id);
      expect(seen.has(id)).toBe(false);
      seen.add(id);
      if (scenario === "paginated") expect(context?.flow.name).toMatch(/International priority/);
    }
    if (page < 3) fireEvent.click(screen.getByRole("button", { name: "Next page" }));
  }
  expect(seen.size).toBe(scenario === "paginated" ? 12 : 27);
});

test.each(["delivery-rescheduling-p2", "international-priority-delivery-rescheduling-and-exception-resolution"])(
  "the %s flow count opens calls with matching detail contexts", flowId => {
    vi.stubGlobal("scrollTo", vi.fn());
    render(<NavigationJourney initialPath={`${path}?flow_id=${flowId}`} />);
    const links = screen.getAllByRole("link", { name: /Open call/ });
    for (const link of links) {
      const id = link.getAttribute("href")!.split("/").at(-1)!;
      expect(callContext(id)?.flow.id).toBe(flowId);
    }
  },
);

test.each(["populated", "paginated", "journey"] as const)("the %s detail and flow round trip keeps tenant and call", scenario => {
  vi.stubGlobal("scrollTo", vi.fn());
  const list = render(scenario === "journey"
    ? <NavigationJourney initialPath={path} theme="light" />
    : <CallsPageStory scenario={scenario} theme="light" />);
  fireEvent.click(screen.getByRole("button", { name: "Next page" }));
  const call = screen.getAllByRole("link", { name: /Open call/ })[0];
  const hash = new URL(call.getAttribute("href")!, location.href).hash;
  list.unmount();
  history.replaceState({}, "", hash);
  const detail = render(<CallDetailsStory scenario="ongoing" theme="light" />);
  const crumbs = within(screen.getByRole("navigation", { name: "Breadcrumb" }));
  expect(crumbs.getByRole("link", { name: "Tenants" })).toBeVisible();
  const name = scenario === "journey" ? "Acme" : "Demo workspace";
  const tenantLink = crumbs.getByRole("link", { name });
  const tenantHash = new URL(tenantLink.getAttribute("href")!, location.href).hash;
  const flow = crumbs.getByRole("link", { name: /Delivery rescheduling|International priority/ });
  const href = new URL(flow.getAttribute("href")!, location.href);
  expect(href.searchParams.get("args")).toBe("theme:light");
  detail.unmount();
  history.replaceState({}, "", tenantHash);
  const flows = render(<FlowsPageStory scenario="populated" theme="light" />);
  expect(screen.getAllByText(name).length).toBeGreaterThan(0);
  flows.unmount();
  history.replaceState({}, "", href.hash);
  render(<CallsPageStory scenario="populated" theme="light" />);
  expect(screen.getAllByText(name).length).toBeGreaterThan(0);
  expect(screen.getAllByRole("link", { name: /Open call/ }).some(link =>
    new URL(link.getAttribute("href")!, location.href).hash === hash)).toBe(true);
});

test.each(["?page=10", "?flow_id=delivery-rescheduling&page=10"])(
  "a direct calls link preserves the tenant and filter for %s", query => {
    window.history.replaceState({}, "", `#/admin/tenants/library/calls${query}`);
    render(<CallsPageStory scenario="populated" theme="light" />);
    expect(screen.getByRole("combobox", { name: "Switch tenant" })).toHaveTextContent("City Library");
    expect(screen.getByRole("combobox", { name: "Flow" })).toHaveTextContent(
      query.includes("flow_id") ? "Delivery rescheduling" : "All flows",
    );
  },
);

test("the filtered Calls story shows the remote number and local SIP line in both directions", () => {
  window.history.replaceState({}, "", "#/admin/tenants/library/calls?flow_id=delivery-rescheduling&page=10");
  render(<CallsPageStory scenario="populated" theme="light" />);
  expect(screen.getByRole("link", { name: /Incoming call, \+15550001001, To Library desk · 101/ })).toBeVisible();
  expect(screen.getByRole("link", { name: /Outgoing call, \+15550001002, From Library desk · 101/ })).toBeVisible();
});

test.each([
  ["018f27cb-6f87-7d1c-a61f-8873cb667342", "+15550001001"],
  ["018f27a2-51d5-77c9-a44f-e5c648bf8495", "+15550001002"],
])("SIP call %s keeps its phone number when opening participant details", (id, number) => {
  vi.stubGlobal("scrollTo", vi.fn());
  history.replaceState({}, "", "#/admin/tenants/library/calls/" + id);
  render(<CallDetailsStory scenario="ongoing" theme="dark" />);
  const caller = screen.getByRole("button", { name: "View Caller details" });
  expect(caller).toHaveTextContent(number);
  fireEvent.click(caller);
  const panel = within(screen.getByRole("region", { name: "Participant details" }));
  expect(panel.getByText(number)).toBeVisible();
  expect(panel.queryByText("Audio input")).toBeNull();
});

test("incoming SIP-only callers show an address instead of a browser connection", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  history.replaceState({}, "", "#/admin/tenants/library/calls/018f271e-4f94-7209-a69c-3df2d1523a3f");
  render(<CallDetailsStory scenario="ongoing" theme="dark" />);
  fireEvent.click(screen.getByRole("button", { name: "View Caller details" }));
  const panel = within(screen.getByRole("region", { name: "Participant details" }));
  expect(panel.getByText("sip:reader@library.example.test")).toBeVisible();
  expect(panel.getByText("Not provided")).toBeVisible();
});
