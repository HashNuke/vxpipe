import { cleanup, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { CallDetailsStory } from "./CallDetailsStory";
import { GuardrailCallDetails } from "./stories/GuardrailCallDetails";

afterEach(cleanup);

test.each(["ended", "loading", "unavailable", "guardrail"] as const)(
  "%s shows the production header with themed story destinations", scenario => {
    render(scenario === "guardrail"
      ? <GuardrailCallDetails scenario="blocked-input" theme="light" />
      : <CallDetailsStory scenario={scenario} theme="light" />);
    const crumbs = within(screen.getByRole("navigation", { name: "Breadcrumb" }));
    const routes = [
      ["Tenants", "tenants-directory", "/admin"],
      ["Demo workspace", "flows-flows", "/admin/tenants/tn_demo_01/flows"],
      ["Delivery rescheduling", "calls-calls", "/admin/tenants/tn_demo_01/calls?flow_id=delivery-rescheduling"],
    ];
    expect(crumbs.getAllByRole("link")).toHaveLength(routes.length);
    for (const [label, story, path] of routes) {
      const link = crumbs.getByRole("link", { name: label });
      const url = new URL(link.getAttribute("href")!, location.href);
      expect(url.searchParams.get("id")).toBe(`vxpipe-console-${story}--populated`);
      expect(url.searchParams.get("args")).toBe("theme:light");
      expect(url.hash).toBe(`#${path}`);
    }
  },
);

test("the recorded example downloads a local sample without calling the tenant API", () => {
  render(<CallDetailsStory scenario="recorded" theme="dark" />);
  const download = screen.getByRole("link", { name: "Download recording" });
  expect(download.getAttribute("href")).toMatch(/sample-recording\.mka|^data:audio/);
  expect(download.getAttribute("download")).toMatch(/^call-.+\.mka$/);
});
