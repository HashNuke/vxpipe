import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { NavigationJourney } from "./NavigationJourney";

afterEach(cleanup);

async function openConnection(name: string) {
  const button = await screen.findByRole("button", { name });
  await act(async () => { fireEvent.click(button); });
}

async function saveConnection() {
  const dialog = screen.getByRole("dialog");
  const save = within(dialog).getByRole("button", { name: "Save" });
  await act(async () => { fireEvent.click(save); });
  await waitFor(() => expect(dialog).not.toBeInTheDocument());
}

test("getting started opens saved settings through the production credential controls", async () => {
  render(<NavigationJourney initialPath="/getting-started" />);
  await openConnection("Add Deepgram");
  fireEvent.change(await screen.findByLabelText("API key"), { target: { value: "fixture" } });
  await saveConnection();
  await openConnection("Review Deepgram");
  expect(await screen.findByRole("button", { name: "Edit" })).toBeVisible();
  expect(screen.queryByDisplayValue("fixture")).toBeNull();
});

test("getting started loads Telnyx settings using the same scoped application dialog", async () => {
  render(<NavigationJourney initialPath="/getting-started" />);
  await openConnection("Add Telnyx");
  expect(await screen.findByRole("tab", { name: "SIP credentials" })).toBeVisible();
});

test("tenant Telnyx application ID survives saving and reviewing onboarding credentials", async () => {
  render(<NavigationJourney initialPath="/getting-started" />);
  await openConnection("Add Telnyx");
  for (const [label, value] of [["Voice API application ID", "demo-app"], ["API key", "fixture"], ["Public key", "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="]]) {
    fireEvent.change(await screen.findByLabelText(label), { target: { value } });
  }
  await saveConnection();
  await openConnection("Review Telnyx");
  expect(await screen.findByDisplayValue("demo-app")).toBeVisible();
});

test("Platform MCP setup explains authoring and keeps the dashboard accessible", async () => {
  render(<NavigationJourney initialPath="/getting-started" />);
  const setup = await screen.findByRole("button", { name: "Connect MCP" });
  expect(screen.queryByRole("tablist")).toBeNull();
  expect(screen.queryByRole("button", { name: "Go to dashboard" })).toBeNull();
  fireEvent.click(setup);
  expect(screen.queryByRole("heading", { name: "Connect your services" })).toBeNull();
  expect(screen.getByRole("list", { name: "Setup progress" })).toBeVisible();
  expect(screen.queryByRole("heading", { name: "Set up your first call" })).toBeNull();
  expect(screen.getByRole("heading", { level: 1, name: /Use a coding agent/ })).toBeVisible();
  expect(screen.getByRole("heading", { name: /Use a coding agent/ })).toHaveFocus();
  expect(screen.getByText("https://vxpipe.example/mcp")).toBeVisible();
  expect(screen.getByRole("link", { name: /vxpipe-flow-editor/ })).toHaveAttribute("href", "https://vxpipe.com/docs/skills");
  for (const [name, command] of [
    ["Codex", "codex mcp add vxpipe --url https://vxpipe.example/mcp"],
    ["Claude Code", "claude mcp add --transport http vxpipe https://vxpipe.example/mcp"],
    ["OpenCode CLI", "opencode mcp add vxpipe --url https://vxpipe.example/mcp"],
  ]) {
    fireEvent.mouseDown(screen.getByRole("tab", { name }), { button: 0 });
    expect(screen.getByRole("tabpanel")).toHaveTextContent(command);
    expect(screen.queryByRole("button", { name: "Copy MCP URL" })).toBeNull();
  }
  expect(screen.getByRole("button", { name: "Go to dashboard" })).toBeEnabled();
  fireEvent.click(screen.getByRole("button", { name: "Services" }));
  expect(screen.getByRole("heading", { name: "Connect your services" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Platform MCP" }));
  expect(screen.getByRole("heading", { name: /Use a coding agent/ })).toHaveFocus();
  fireEvent.click(screen.getByRole("button", { name: "Back to services" }));
  expect(screen.getByRole("heading", { name: "Connect your services" })).toBeVisible();
  expect(screen.getByRole("button", { name: "Connect MCP" })).toHaveFocus();
  expect(screen.queryByRole("tablist")).toBeNull();
});

test("both setup tasks can be skipped from the progress list", async () => {
  render(<NavigationJourney initialPath="/getting-started" />);
  const progress = await screen.findByRole("list", { name: "Setup progress" });
  expect(within(progress).getAllByText("Optional")).toHaveLength(2);
  fireEvent.click(screen.getByRole("button", { name: "Platform MCP" }));
  fireEvent.click(screen.getByRole("button", { name: "Go to dashboard" }));
  expect(await screen.findByRole("heading", { name: "Dashboard" })).toBeVisible();
});
