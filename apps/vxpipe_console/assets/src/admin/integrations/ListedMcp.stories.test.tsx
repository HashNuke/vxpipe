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
