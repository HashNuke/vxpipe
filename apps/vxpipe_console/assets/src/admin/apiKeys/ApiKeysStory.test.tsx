import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { NavigationJourney } from "../navigation/NavigationJourney";
import { ApiKeysStory } from "./ApiKeysStory";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  window.history.replaceState({}, "", "/");
});

test.each(["standalone", "journey"])("%s uses the Console breadcrumb only during creation", async host => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(host === "standalone" ? <ApiKeysStory /> : <NavigationJourney initialPath="/api-keys" />);
  fireEvent.click(await screen.findByRole("button", { name: "Create API key" }));
  await screen.findByRole("heading", { name: "New API Key" });
  const nav = screen.getByRole("navigation", { name: "Breadcrumb" });
  expect(within(nav).getAllByRole("button")).toHaveLength(1);
  fireEvent.click(within(nav).getByRole("button", { name: "API Keys" }));
  expect(await screen.findByRole("table", { name: "API keys" })).toBeVisible();
  expect(screen.queryByRole("navigation", { name: "Breadcrumb" })).toBeNull();
});
