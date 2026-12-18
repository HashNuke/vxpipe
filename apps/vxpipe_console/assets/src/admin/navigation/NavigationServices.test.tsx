import { NavigationJourney } from "./NavigationJourney";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { NavigationServices } from "./NavigationServices";
import { SetupStory } from "../stories/SetupStory";

afterEach(cleanup);

test("read-only platform navigation opens the production directory without write actions", async () => {
  render(<NavigationServices platform readOnly tenant={{ key: "demo", name: "Demo" }} onNavigate={() => undefined} />);
  expect(await screen.findByRole("link", { name: "AI models" })).toHaveAttribute("href", "/platform/services/ai");
  expect(await screen.findByRole("article", { name: "Google AI Studio" })).toBeVisible();
  expect(screen.queryByRole("button", { name: "Connect MCP" })).toBeNull();
  expect(screen.getByRole("button", { name: "Edit Telnyx" })).toBeDisabled();
});

test("configured platform setup opens production Telnyx settings", async () => {
  render(<SetupStory scenario="platform-configured" theme="dark" />);
  fireEvent.click(await screen.findByRole("button", { name: "Edit Telnyx" }));
  expect(await screen.findByDisplayValue("2912345678901234567")).toBeVisible();
  expect(screen.queryByText(/could not be loaded/i)).toBeNull();
});

test("tenant breadcrumb navigates out of the directory", async () => {
  const navigate = vi.fn();
  render(<NavigationServices tenant={{ key: "demo", name: "Library" }} onNavigate={navigate} />);
  fireEvent.click(await screen.findByRole("link", { name: "Library" }));
  expect(navigate).toHaveBeenCalledWith("/t/demo/dashboard");
});

test("the read-only light journey preserves the requested platform category and shell", async () => {
  render(<NavigationJourney initialPath="/platform/services/telephony" persona="platform-reader" theme="light" />);
  expect(await screen.findByRole("article", { name: "Telnyx" })).toBeVisible();
  expect(screen.queryByRole("article", { name: "Google AI Studio" })).toBeNull();
  expect(document.querySelectorAll(".vx-admin")).toHaveLength(1);
});
