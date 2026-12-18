import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { McpServicesStory } from "./McpServicesStory";
import { directoryFixture } from "./directoryFixture";

afterEach(cleanup);

test("calendar and CRM load different listings and open production settings", async () => {
  render(<McpServicesStory scenario="directory-calendar" />);
  expect(await screen.findByRole("button", { name: "Connect Cal.com" })).toBeVisible();
  fireEvent.click(await screen.findByRole("link", { name: /CRM/ }));
  fireEvent.click(await screen.findByRole("button", { name: "Connect HubSpot" }));
  expect(await screen.findByRole("dialog")).toBeVisible();
  expect(screen.queryByRole("article", { name: "Cal.com" })).toBeNull();
});

test("a failed directory page retries without losing the first result", async () => {
  render(<McpServicesStory scenario="directory-page-error" />);
  fireEvent.click(await screen.findByRole("button", { name: "Next" }));
  await screen.findByRole("button", { name: "Retry page" });
  expect(screen.getByRole("article", { name: "Cal.com" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Retry page" }));
  expect(await screen.findByRole("button", { name: "Connect Google Calendar" })).toBeVisible();
});

test("retry recovers the local connection inventory", async () => {
  render(<McpServicesStory scenario="directory-connections-error" />);
  fireEvent.click(await screen.findByRole("button", { name: "Retry connections" }));
  expect(await screen.findByRole("button", { name: "Manage Office tools" })).toBeVisible();
});

test("the read-only inventory offers no new connections", async () => {
  render(<McpServicesStory scenario="read-only" />);
  expect(await screen.findByRole("button", { name: "Manage Office tools" })).toBeVisible();
  expect(screen.queryByRole("button", { name: "Connect MCP" })).toBeNull();
  expect(screen.queryByRole("button", { name: "Connect SIP" })).toBeNull();
});

test("tenant integration managers can manage MCP without credential mutation controls", async () => {
  render(<McpServicesStory scenario="connected" canManagePlatform={false} />);
  expect(await screen.findByRole("button", { name: "Manage Office tools" })).toBeEnabled();
  expect(screen.queryByRole("button", { name: /Remove Google/ })).toBeNull();
});

test("connecting a listed anonymous MCP preserves existing settings and its listing", async () => {
  render(<McpServicesStory scenario="directory-expanded" />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect Example knowledge" }));
  await screen.findByRole("dialog");
  fireEvent.click(screen.getByRole("button", { name: "Connect" }));
  expect(await screen.findByRole("button", { name: "Manage Example knowledge" })).toBeVisible();
  fireEvent.click(screen.getByRole("link", { name: "Connected integrations" }));
  await screen.findByRole("button", { name: "Manage Office tools" });
  fireEvent.click(screen.getByRole("button", { name: "Manage Example knowledge" }));
  fireEvent.click(await screen.findByRole("button", { name: "Disconnect" }));
  await waitFor(() => expect(screen.queryByRole("button", { name: "Manage Example knowledge" })).toBeNull());
  expect(await screen.findByRole("button", { name: "Manage Office tools" })).toBeVisible();
});

test("listed OAuth remains manageable after the handoff and appears once in search", async () => {
  const request = directoryFixture("calcom", true);
  const post = (body: object) => ({ method: "POST", body: JSON.stringify(body) });
  const calendar = await (await request("/integrations?category=calendar")).json();
  const { listing } = calendar.page.items[0];
  const { connection_id } = await (await request("/mcp-oauth", post({ listing, revision: "0" }))).json();
  const before = await (await request("/integrations?category=connected")).json();
  expect(before.mcp_connections).toHaveLength(0);
  request.completeAuthorization();
  const { connection } = await (await request("/mcp-connections/" + connection_id)).json();
  const { discovery } = await (await request("/mcp-discovery", post({ connection_id, generation: connection.generation, revision: "0" }))).json();
  const search = await (await request("/integrations?q=Cal.com")).json();
  expect.soft(connection.oauth?.registration_method).toBe("cimd");
  expect.soft(discovery).toMatchObject({ connection_id, endpoint: connection.endpoint, outcome: "oauth", generation: connection.generation });
  expect(search.page.items).toHaveLength(1);
  expect(search.page.items[0].mcp_connections[0].id).toBe(connection_id);
});

test("the loading preview remains pending for review until cancelled", async () => {
  const request = directoryFixture("directory-loading", true);
  const controller = new AbortController();
  const response = request("/integrations?category=calendar", { signal: controller.signal });
  controller.abort();
  await expect(response).rejects.toMatchObject({ name: "AbortError" });
});
