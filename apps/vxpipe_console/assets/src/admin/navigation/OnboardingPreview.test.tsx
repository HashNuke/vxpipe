import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { NavigationJourney } from "./NavigationJourney";

afterEach(cleanup);

test("getting started opens saved settings through the production credential controls", async () => {
  render(<NavigationJourney initialPath="/getting-started" />);
  fireEvent.click(await screen.findByRole("button", { name: "Add Deepgram" }));
  fireEvent.change(await screen.findByLabelText("API key"), { target: { value: "fixture" } });
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  fireEvent.click(await screen.findByRole("button", { name: "Review Deepgram" }));
  expect(await screen.findByRole("button", { name: "Edit" })).toBeVisible();
  expect(screen.queryByDisplayValue("fixture")).toBeNull();
});

test("getting started loads Telnyx settings using the same scoped application dialog", async () => {
  render(<NavigationJourney initialPath="/getting-started" />);
  fireEvent.click(await screen.findByRole("button", { name: "Add Telnyx" }));
  expect(await screen.findByRole("tab", { name: "SIP credentials" })).toBeVisible();
});

test("tenant Telnyx application ID survives saving and reviewing onboarding credentials", async () => {
  render(<NavigationJourney initialPath="/getting-started" />);
  fireEvent.click(await screen.findByRole("button", { name: "Add Telnyx" }));
  for (const [label, value] of [["Voice API application ID", "demo-app"], ["API key", "fixture"], ["Public key", "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="]]) {
    fireEvent.change(await screen.findByLabelText(label), { target: { value } });
  }
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  fireEvent.click(await screen.findByRole("button", { name: "Review Telnyx" }));
  expect(await screen.findByDisplayValue("demo-app")).toBeVisible();
});
