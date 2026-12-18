import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { NavigationJourney } from "./NavigationJourney";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  history.replaceState(null, "", "/");
});

test("the untargeted transfer desk links to the room creation screen inside Storybook", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<NavigationJourney initialPath="/samples/transfer" />);
  expect(screen.getByRole("button", { name: "Connect transfer desk" })).toBeDisabled();
  expect(screen.getByRole("status")).toHaveTextContent("Desk offline");
  fireEvent.click(screen.getByRole("link", { name: "Voice console" }));
  expect(screen.getByRole("heading", { name: "Open a room in Vxpipe." })).toBeVisible();
  expect(screen.getByRole("button", { name: "Create room" })).toBeEnabled();
  history.back();
  expect(await screen.findByRole("button", { name: "Connect transfer desk" })).toBeDisabled();
});

test("room creation stays offline and shows the recoverable gateway error", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  const request = vi.fn();
  vi.stubGlobal("fetch", request);
  render(<NavigationJourney initialPath="/samples/voice" />);
  fireEvent.click(screen.getByRole("button", { name: "Create room" }));
  expect(await screen.findByRole("alert")).toHaveTextContent("The gateway could not create a room. Check that bin/dev is running, then try again.");
  expect(screen.getByRole("button", { name: "Create room" })).toBeEnabled();
  expect(request).not.toHaveBeenCalled();
});
