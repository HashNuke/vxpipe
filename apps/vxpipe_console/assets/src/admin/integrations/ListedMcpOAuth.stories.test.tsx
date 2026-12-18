import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import meta, { SavedDuringOutage } from "./ListedMcpOAuth.stories";

afterEach(cleanup);

test("closing the saved OAuth dialog during an outage exposes the local directory", async () => {
  render(<meta.component {...SavedDuringOutage.args} />);
  fireEvent.click(await screen.findByRole("button", { name: "Manage Calendar tools" }));
  const dialog = await screen.findByRole("dialog");
  fireEvent.click(within(dialog).getByText("Close", { selector: "button" }));
  expect(screen.queryByText(/Public directory unavailable/)).toBeNull();
  for (const [category, name] of [["AI models", "Google AI Studio"], ["Telephony", "Telnyx"], ["Connected integrations", "Calendar tools"]]) {
    fireEvent.click(screen.getByRole("link", { name: category }));
    expect(await screen.findByRole("article", { name })).toBeVisible();
  }
  fireEvent.click(screen.getByRole("button", { name: "Manage Calendar tools" }));
  expect(await screen.findByRole("tab", { name: "Tools" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Disconnect" }));
  expect(await screen.findByText("No connected integrations")).toBeVisible();
});

test("the directory owns the dialog and closes it after a simulated sign-in handoff", async () => {
  render(<meta.component />);
  expect(screen.queryByRole("dialog")).toBeNull();
  fireEvent.click(await screen.findByRole("button", { name: "Connect Calendar tools" }));
  const dialog = within(await screen.findByRole("dialog"));
  const connect = await dialog.findByRole("button", { name: /sign in|continue|connect$/i });
  await waitFor(() => expect(connect).toBeEnabled());
  fireEvent.click(connect);
  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
});
