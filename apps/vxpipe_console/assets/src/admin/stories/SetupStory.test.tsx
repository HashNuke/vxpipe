import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { SetupStory } from "./SetupStory";

afterEach(cleanup);

test("tenant setup offers the same provider actions as the production directory", async () => {
  render(<SetupStory scenario="choose-services" theme="dark" />);
  fireEvent.click(await screen.findByRole("link", { name: "AI models" }));
  fireEvent.click(await screen.findByRole("button", { name: "Connect Deepgram" }));
  expect(await screen.findByLabelText("API key")).toBeVisible();
});

test("inherited credentials can be overridden without exposing a platform key", async () => {
  render(<SetupStory scenario="inherited-services" theme="dark" />);
  fireEvent.click(await screen.findByRole("button", { name: "Edit Deepgram" }));
  fireEvent.click(await screen.findByRole("button", { name: /Override/ }));
  expect(await screen.findByLabelText("API key")).toHaveValue("");
});

test("configured tenant Telnyx loads the saved SIP identity from the production settings endpoint", async () => {
  render(<SetupStory scenario="telnyx-override" sipPreview="saved" theme="dark" />);
  fireEvent.click(await screen.findByRole("button", { name: "Edit Telnyx" }));
  fireEvent.mouseDown(await screen.findByRole("tab", { name: "SIP credentials" }), { button: 0 });
  expect(await screen.findByRole("button", { name: "Remove demoSupport" })).toBeDisabled();
});

test("tenant preparation uses only the production setup header", () => {
  render(<SetupStory scenario="creating-tenant" theme="dark" />);
  expect(screen.queryByRole("navigation", { name: "Breadcrumb" })).toBeNull();
});
