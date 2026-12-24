import { adminStoryHref } from "./adminStoryHref";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { ServiceInventoryStory } from "./stories/ResourceStories";

afterEach(() => {
  cleanup();
  history.replaceState({}, "", "/");
});

test("the integration link opens the tenant inventory with its scope and theme", async () => {
  const path = "/admin/tenants/library/services";
  const link = new URL(adminStoryHref(path, "dark"), location.href);
  expect(link.searchParams.get("id")).toBe("vxpipe-console-integrations-tenant-inventory--populated");
  expect(link.searchParams.get("args")).toBe("theme:dark");
  expect(link.hash).toBe("#" + path);
  history.replaceState({}, "", link.hash);
  render(<ServiceInventoryStory scenario="populated" theme="dark" />);
  expect(await screen.findByRole("article", { name: "Google AI Studio" })).toBeVisible();
  expect(screen.getByRole("link", { name: "City Library" })).toBeVisible();
});

test("tenant inventory opens an existing credential from the production directory", async () => {
  render(<ServiceInventoryStory scenario="populated" theme="dark" />);
  expect(await screen.findByRole("article", { name: "Google AI Studio" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Edit Google AI Studio" }));
  fireEvent.click(await screen.findByRole("button", { name: "Edit" }));
  expect(await screen.findByLabelText("API key")).toHaveValue("");
  await waitFor(() => expect(screen.getByRole("dialog")).toBeVisible());
});

test.each([
  ["duplicate-conflict", /binding already exists/],
  ["save-failure", /credentials could not be saved/i],
  ["validation-error", /credentials were rejected/i],
  ["save-success", /Service saved/],
] as const)("credential submission shows the %s result", async (scenario, message) => {
  render(<ServiceInventoryStory scenario={scenario} theme="dark" />);
  const connect = await screen.findByRole("button", { name: "Connect Google AI Studio" });
  // Opening the dialog resets provider secrets in an effect. Finish it before typing.
  await act(async () => { fireEvent.click(connect); });
  const apiKey = screen.getByLabelText("API key");
  fireEvent.change(apiKey, { target: { value: "fixture" } });
  expect(apiKey).toHaveValue("fixture");
  const save = screen.getByRole("button", { name: "Save" });
  await act(async () => { fireEvent.click(save); });
  expect(screen.getByText(message)).toBeVisible();
  if (scenario !== "save-success") expect(screen.getByLabelText("API key")).toHaveValue("");
});

test("retry restores the saved inventory after an unavailable response", async () => {
  render(<ServiceInventoryStory scenario="unavailable" theme="dark" />);
  fireEvent.click(await screen.findByRole("button", { name: "Retry connections" }));
  expect(await screen.findByRole("button", { name: "Edit Google AI Studio" })).toBeVisible();
});

test("partial directory can be refreshed", async () => {
  render(<ServiceInventoryStory scenario="partial" theme="dark" />);
  fireEvent.click(await screen.findByRole("button", { name: "Retry directory" }));
  await waitFor(() => expect(screen.queryByRole("button", { name: "Retry directory" })).toBeNull());
});

test("tenant inventory accepts a custom MCP without a provider request", async () => {
  render(<ServiceInventoryStory scenario="empty" theme="dark" />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect MCP" }));
  fireEvent.change(screen.getByLabelText("MCP server URL"), { target: { value: "https://example.test/mcp" } });
  await screen.findByText("Server accepts connections without authentication.");
  fireEvent.click(screen.getByRole("button", { name: "Connect" }));
  expect(await screen.findByRole("button", { name: "Manage Fixture tools" })).toBeVisible();
});
