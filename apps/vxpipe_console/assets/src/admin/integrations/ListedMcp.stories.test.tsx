import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import meta, { Anonymous, ReadOnly, SavedDuringOutage } from "./ListedMcp.stories";

afterEach(cleanup);

test.each([
  ["read-only", ReadOnly.args],
  ["offline", SavedDuringOutage.args],
] as const)("the %s directory shows one saved Calendar connection", async (_, args) => {
  render(<meta.component {...args} />);
  const row = await screen.findByRole("article", { name: "Calendar tools" });
  expect(within(row).getByText("Connected")).toBeInTheDocument();
  expect(within(row).queryByRole("button", { name: "Connect Calendar tools" })).toBeNull();
});

test("connecting the anonymous listing refreshes its row and opens the saved tools", async () => {
  render(<meta.component {...Anonymous.args} />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect Calendar tools" }));
  const dialog = await screen.findByRole("dialog", { name: "Connect Calendar tools" });
  fireEvent.click(within(dialog).getByRole("button", { name: "Connect" }));
  fireEvent.click(await screen.findByRole("button", { name: "Manage Calendar tools" }));
  fireEvent.mouseDown(await screen.findByRole("tab", { name: "Tools" }), { button: 0 });
  expect(await screen.findByText("list_events")).toBeVisible();
});

test.each(["dark", "light"] as const)("the listed directory respects the %s theme", async theme => {
  render(<meta.component theme={theme} />);
  expect((await screen.findByRole("article", { name: "Calendar tools" })).closest("[data-theme]")).toHaveAttribute("data-theme", theme);
});

test("editable listings offer both tenant connection actions", async () => {
  render(<meta.component {...Anonymous.args} />);
  await screen.findByRole("article", { name: "Calendar tools" });
  expect(screen.getByRole("button", { name: "Connect SIP" })).toBeVisible();
  expect(screen.getByRole("button", { name: "Connect MCP" })).toBeVisible();
});

test("read-only listings hide both tenant connection actions", async () => {
  render(<meta.component {...ReadOnly.args} />);
  await screen.findByRole("article", { name: "Calendar tools" });
  expect(screen.queryByRole("button", { name: "Connect SIP" })).toBeNull();
  expect(screen.queryByRole("button", { name: "Connect MCP" })).toBeNull();
});

test("during an outage each category shows its own local results", async () => {
  render(<meta.component {...SavedDuringOutage.args} />);
  await screen.findByRole("article", { name: "Calendar tools" });
  for (const [category, item] of [["AI models", "Google AI Studio"], ["Telephony", "Telnyx"], ["Connected integrations", "Calendar tools"]]) {
    fireEvent.click(screen.getByRole("link", { name: category }));
    expect(await screen.findByRole("article", { name: item })).toBeVisible();
    expect(screen.getAllByRole("article")).toHaveLength(1);
  }
});

test("the directory has one tenant breadcrumb independent of the selected category", async () => {
  render(<meta.component />);
  await screen.findByRole("article", { name: "Calendar tools" });
  const breadcrumb = screen.getByRole("navigation", { name: "Breadcrumb" });
  expect(breadcrumb).toHaveTextContent("FixtureIntegrations");
  expect(screen.queryByRole("navigation", { name: "Integration breadcrumb" })).toBeNull();
});

test.each([["AI models", "Google AI Studio"], ["Telephony", "Telnyx"]])("opens %s provider settings", async (category, provider) => {
  render(<meta.component {...SavedDuringOutage.args} />);
  await screen.findByRole("article", { name: "Calendar tools" });
  fireEvent.click(screen.getByRole("link", { name: category }));
  fireEvent.click(await screen.findByRole("button", { name: "Connect " + provider }));
  expect(await screen.findByLabelText(/API key/i)).toBeVisible();
});

test("choosing another region clears the credential and updates the locked destination", async () => {
  render(<meta.component endpointMode="region" authentication="bearer" />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect Intercom" }));
  expect(screen.queryByLabelText("Bearer token")).toBeNull();
  fireEvent.change(screen.getByLabelText("Region"), {target: {value: "https://mcp.eu.intercom.com/mcp"}});
  expect(screen.getByLabelText("Region")).toHaveFocus();
  expect(screen.getByText("https://mcp.eu.intercom.com/mcp")).toBeVisible();
  fireEvent.change(screen.getByLabelText("Bearer token"), {target: {value: "test"}});
  fireEvent.change(screen.getByLabelText("Region"), {target: {value: "https://mcp.intercom.com/mcp"}});
  expect(screen.getByLabelText("Bearer token")).toHaveValue("");
});

test("a custom listing opens a blank custom setup with guidance", async () => {
  render(<meta.component endpointMode="custom" />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect Calendar tools" }));
  expect(screen.getByLabelText("MCP server URL")).toHaveValue("");
  expect(screen.getByText(/Copy the server URL/)).toBeVisible();
  expect(screen.getByRole("link",{name:"Setup"})).toBeVisible();
});

test("the selected URL saves a listed connection", async () => {
  render(<meta.component endpointMode="region" authentication="bearer" />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect Intercom" }));
  fireEvent.change(screen.getByLabelText("Region"), { target: { value: "https://mcp.eu.intercom.com/mcp" } });
  fireEvent.change(screen.getByLabelText("Bearer token"), { target: { value: "fixture" } });
  fireEvent.click(screen.getByRole("button", { name: "Connect" }));
  fireEvent.click(await screen.findByRole("button", { name: "Manage Intercom" }));
  expect(await screen.findByText("https://mcp.eu.intercom.com/mcp")).toBeVisible();
  expect(screen.queryByLabelText("Region")).toBeNull();
});

test("a shortcut saves a custom account and isolates credentials across URL edits", async () => {
  render(<meta.component endpointMode="custom" />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect Calendar tools" }));
  const url = screen.getByLabelText("MCP server URL");
  fireEvent.change(url, { target: { value: "http://invalid.test" } });
  expect(screen.getByRole("button", { name: "Connect" })).toBeDisabled();
  expect(screen.getByText(/Enter a complete HTTPS/)).toBeVisible();
  fireEvent.change(url, { target: { value: "https://old.example.test/mcp" } });
  const bearer = () => fireEvent.change(screen.getByLabelText("Authentication Type"), { target: { value: "bearer" } });
  bearer();
  fireEvent.change(screen.getByLabelText("Bearer token"), { target: { value: "fixture" } });
  fireEvent.change(url, { target: { value: "https://account.example.test/mcp" } });
  bearer();
  expect(screen.getByLabelText("Bearer token")).toHaveValue("");
  fireEvent.change(screen.getByLabelText("Bearer token"), { target: { value: "replacement" } });
  fireEvent.click(screen.getByRole("button", { name: "Connect" }));
  await screen.findByRole("button", { name: "Connect Calendar tools" });
  fireEvent.click(screen.getByRole("link", { name: "Connected integrations" }));
  expect(await screen.findByRole("button", { name: "Manage Fixture tools" })).toBeVisible();
});

test("a custom US account leaves only EU available for listed setup", async () => {
  render(<meta.component endpointMode="region" authentication="bearer" connected />);
  expect(await screen.findByRole("button", { name: "Manage US account" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Connect Intercom" }));
  expect(screen.queryByRole("option", { name: "United States" })).toBeNull();
  expect(screen.getByRole("option", { name: "European Union" })).toBeEnabled();
});
