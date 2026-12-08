import { cleanup, render, screen, within } from "@testing-library/react";
import { afterEach, beforeEach, expect, test, vi } from "vitest";
import calls from "../FlowCallsPage.stories";
import flows from "../TenantFlowsPage.stories";
import services from "../TenantServicesPage.stories";
vi.mock("@vxpipe/react", () => ({ CallConsole: () => <div>Call inspector</div> }));
vi.mock("../flowEditor/flow-canvas", () => ({ FlowCanvas: () => <div>Editor canvas</div> }));
beforeEach(() => { vi.spyOn(window, "scrollTo").mockImplementation(() => undefined); });
afterEach(() => { cleanup(); window.history.replaceState({}, "", "/"); });
test.each([["Calls", calls], ["Flows", flows], ["Integrations", services]] as const)("%s page states use the shared sidebar", (title, meta) => {
  const Story = meta.render;
  render(<Story scenario="populated" theme="dark" />);
  expect(screen.getAllByRole("complementary", { name: "Console navigation" })).toHaveLength(1);
  expect(screen.getByRole("heading", { name: title, level: 1 })).toBeVisible();
  expect(screen.queryByRole("navigation", { name: "Tenant workspace" })).not.toBeInTheDocument();
  expect(within(screen.getByRole("navigation", { name: "Tenant" })).getByRole("link", { name: title })).toHaveAttribute("aria-current", "page");
});

test("history links point to the standalone history story", async () => {
  const { callDetailsStoryHref } = await import("../adminStoryHref");
  const url = new URL(callDetailsStoryHref("tenant", "call", "dark"), "http://storybook.test");
  expect(url.searchParams.get("id")).toBe("vxpipe-console-calls-history--ongoing");
});

test("directory fixture rows open that tenant's sidebar dashboard", async () => {
  const { TenantDirectoryStory } = await import("./ResourceStories");
  render(<TenantDirectoryStory scenario="populated" theme="dark" />);
  expect(screen.queryByRole("navigation", { name: "Breadcrumb" })).not.toBeInTheDocument();
  const { fireEvent } = await import("@testing-library/react");
  fireEvent.click(screen.getByRole("link", { name: "View Courier operations" }));
  expect(screen.getByRole("heading", { name: "Dashboard", level: 1 })).toBeVisible();
  expect(screen.getByRole("combobox", { name: "Switch tenant" })).toHaveTextContent("Courier operations");
});

test("member authority survives switching from an account story to a tenant", async () => {
  const { AuthenticationStory } = await import("./AuthenticationStory");
  const { fireEvent } = await import("@testing-library/react");
  render(<AuthenticationStory actor="member" initialPath="/account" followLocation={false} />);
  fireEvent.click(screen.getByRole("link", { name: "Back to tenants" }));
  fireEvent.click(screen.getByRole("combobox", { name: "Switch tenant" }));
  fireEvent.click(await screen.findByRole("option", { name: /Acme/ }));
  expect(screen.getByRole("heading", { name: "Dashboard", level: 1 })).toBeVisible();
  expect(screen.queryByRole("navigation", { name: "Platform" })).not.toBeInTheDocument();
});

test("shared controls are isolated from page navigation", async () => {
  const { ComponentExamples } = await import("../authentication/ComponentExamples");
  render(<ComponentExamples component="passwords" />);
  expect(screen.queryByText("Vxpipe")).not.toBeInTheDocument();
  expect(screen.queryByRole("complementary")).not.toBeInTheDocument();
  expect(screen.getByLabelText("Password", { exact: true })).toBeVisible();
});

test("call history return links retain the flow filter", async () => {
  const { flows } = await import("../flowFixtures");
  const { CallsPageStory } = await import("./ResourceStories");
  window.history.replaceState({}, "", `#/admin/tenants/tn_demo_01/calls?flow_id=${flows[1].id}`);
  render(<CallsPageStory scenario="populated" theme="dark" />);
  expect(screen.getByRole("combobox", { name: "Flow" })).toHaveTextContent("Appointment reminders");
});

test.each(["choose-services"] as const)("%s identifies the tenant above its content", async scenario => {
  const { SetupStory } = await import("./SetupStory");
  render(<SetupStory scenario={scenario} theme="dark" />);
  expect(within(screen.getByRole("main")).getByText("Demo", { exact: true })).toBeVisible();
});

test("API key creation breadcrumb returns to Settings inventory", async () => {
  const { SetupStory } = await import("./SetupStory");
  const { fireEvent } = await import("@testing-library/react");
  render(<SetupStory scenario="api-key-full-access" theme="dark" />);
  const breadcrumb = screen.getByRole("navigation", { name: "Breadcrumb" });
  fireEvent.click(await within(breadcrumb).findByRole("button", { name: "API Keys" }));
  expect(await screen.findByRole("table", { name: "API keys" })).toBeVisible();
});
