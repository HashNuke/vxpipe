import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import meta, { BrokenLogo, DirectoryUnavailable } from "./DirectoryRecovery.stories";

afterEach(cleanup);

test.each([BrokenLogo, DirectoryUnavailable])("tenant recovery keeps local providers available", async story => {
  render(<meta.component {...story.args} />);
  fireEvent.click(await screen.findByRole("link", { name: "AI models" }));
  expect(await screen.findByRole("article", { name: "Google AI Studio" })).toBeVisible();
  expect(screen.queryByRole("article", { name: "Team tools" })).toBeNull();
  fireEvent.click(screen.getByRole("link", { name: "Telephony" }));
  expect(await screen.findByRole("article", { name: "Telnyx" })).toBeVisible();
});

test("the outage fallback combines built-ins with saved tools until disconnected", async () => {
  render(<meta.component {...DirectoryUnavailable.args} />);
  expect(await screen.findByRole("article", { name: "Team tools" })).toBeVisible();
  expect(screen.getByRole("article", { name: "Google AI Studio" })).toBeVisible();
  expect(screen.getByRole("article", { name: "Telnyx" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Manage Team tools" }));
  fireEvent.click(await screen.findByRole("button", { name: "Disconnect" }));
  await waitFor(() => expect(screen.queryByRole("article", { name: "Team tools" })).toBeNull());
});
