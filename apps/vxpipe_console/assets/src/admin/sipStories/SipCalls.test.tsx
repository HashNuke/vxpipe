import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { SipReview } from "./SipReview";
import { CallDirectory } from "./SipCalls.stories";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  history.replaceState({}, "", "/");
});

test.each(["calls", "directory"])("%s opens SIP details and returns to a filtered Console list", scenario => {
  vi.stubGlobal("scrollTo", vi.fn());
  const story = scenario === "calls" ? <SipReview page="calls" /> : <CallDirectory />;
  const list = render(story);
  expect(screen.getByRole("region", { name: "Call directory" })).toBeVisible();
  const links = screen.getAllByRole("link", { name: /Open call/ });
  expect(links).toHaveLength(scenario === "calls" ? 5 : 2);
  expect(links[0]).toHaveAttribute("target", "_blank");
  const url = new URL(links[0].getAttribute("href")!, location.href);
  expect(url.searchParams.get("id")).toBe(scenario === "calls"
    ? "vxpipe-console-calls-sip-calls--calls" : "vxpipe-console-calls-sip-calls--call-directory");
  list.unmount();
  history.replaceState({}, "", url.hash);
  const detail = render(story);
  expect(screen.getByRole("link", { name: "City Library" })).toBeVisible();
  expect(screen.getByRole("button", { name: "Audio Quality" })).toBeVisible();
  const flow = screen.getByRole("link", { name: "Library enquiries" });
  const back = new URL(flow.getAttribute("href")!, location.href);
  detail.unmount();
  history.replaceState({}, "", back.hash);
  render(story);
  expect(screen.getByRole("combobox", { name: "Flow" })).toHaveTextContent("Library enquiries");
  expect(screen.getAllByRole("link", { name: /Open call/ })).toHaveLength(2);
  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(screen.getByRole("option", { name: "All flows" }));
  expect(screen.getAllByRole("link", { name: /Open call/ })).toHaveLength(links.length);
});

test.each(["calls", "directory"])("%s restores a SIP filter after sidebar navigation", async scenario => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(scenario === "calls" ? <SipReview page="calls" /> : <CallDirectory />);
  const flow = scenario === "calls" ? "Renewal reminders" : "Library enquiries";
  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(screen.getByRole("option", { name: flow }));
  fireEvent.click(screen.getByRole("link", { name: "Tenants" }));
  expect(screen.queryByRole("region", { name: "Call directory" })).toBeNull();
  history.back();
  expect(await screen.findByRole("region", { name: "Call directory" })).toBeVisible();
  expect(screen.getByRole("combobox", { name: "Flow" })).toHaveTextContent(flow);
});
