import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import meta, { Connected, RetainedOutage } from "./OAuthReturn.stories";

afterEach(cleanup);

test("a confirmed OAuth return displays the saved tools and allows management", async () => {
  render(<meta.component {...Connected.args} />);
  expect(await screen.findByText("Calendar tools connected.")).toBeVisible();
  fireEvent.click(await screen.findByRole("button", { name: "Manage Calendar tools" }));
  expect(await screen.findByRole("tab", { name: "Tools" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Disconnect" }));
  await waitFor(() => expect(screen.queryByRole("article", { name: "Calendar tools" })).toBeNull());
});

test("recovery can resume from a temporary outage", async () => {
  render(<meta.component {...RetainedOutage.args} />);
  fireEvent.click(await screen.findByRole("button", { name: /retry recovery/i }));
  expect(await screen.findByRole("dialog")).toBeVisible();
});
