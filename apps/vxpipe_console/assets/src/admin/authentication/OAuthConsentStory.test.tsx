import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { OAuthConsentStory } from "./OAuthConsentStory";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

test("an unavailable authorization request has no client metadata and returns to Console", () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<OAuthConsentStory initialStep="unavailable" />);
  expect(screen.getByText(/Start a new connection from your client/)).toBeVisible();
  fireEvent.click(screen.getByRole("link", { name: "Back to Vxpipe" }));
  expect(screen.getByLabelText("Find a tenant")).toBeVisible();
});
