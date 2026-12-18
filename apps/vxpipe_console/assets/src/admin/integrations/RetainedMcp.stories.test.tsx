import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import meta, { CancelledOAuth, ConnectedDuplicate } from "./RetainedMcp.stories";

afterEach(cleanup);

test("a duplicate can be managed through the connected inventory", async () => {
  render(<meta.component {...ConnectedDuplicate.args} />);
  fireEvent.click(await screen.findByRole("button", { name: "Manage Calendar tools" }));
  expect(await screen.findByRole("tab", { name: "Tools" })).toBeVisible();
});

test("cancelled OAuth restores the retained dialog over the production directory", async () => {
  render(<meta.component {...CancelledOAuth.args} />);
  expect(await screen.findByRole("dialog")).toBeVisible();
  expect(screen.getByRole("link", { name: "Connected integrations", hidden: true })).toBeInTheDocument();
});

test("reconnecting changes the next conflict into a management action", async () => {
  render(<meta.component />);
  async function submit() {
    fireEvent.click(await screen.findByRole("button", { name: "Connect MCP" }));
    fireEvent.change(screen.getByLabelText("MCP server URL"), { target: { value: "https://calendar.example.test/mcp" } });
    fireEvent.change(screen.getByLabelText("Authentication Type"), { target: { value: "none" } });
    fireEvent.click(screen.getByRole("button", { name: "Connect" }));
  }
  await submit();
  fireEvent.click(await screen.findByRole("button", { name: "Review reconnect" }));
  fireEvent.change(await screen.findByLabelText("Bearer token"), { target: { value: "fixture" } });
  fireEvent.click(screen.getByRole("button", { name: "Reconnect" }));
  await screen.findByRole("button", { name: "Manage Calendar tools" });
  await submit();
  expect(await screen.findByRole("button", { name: "Manage existing connection" })).toBeVisible();
});
