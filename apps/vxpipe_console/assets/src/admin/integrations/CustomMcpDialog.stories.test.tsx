import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import meta, { Manage, ReadOnly } from "./CustomMcpDialog.stories";

afterEach(cleanup);

test.each([Manage, ReadOnly])("management opens from the production inventory", async story => {
  render(<meta.component {...story.args} />);
  fireEvent.click(await screen.findByRole("button", { name: "Manage Fixture tools" }));
  expect(await screen.findByRole("tab", { name: "Tools" })).toBeVisible();
  expect(await screen.findByLabelText("Bearer token saved")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Disconnect" }) !== null).toBe(!story.args?.readOnly);
});

test("a custom connection starts from the directory", async () => {
  render(<meta.component />);
  expect(screen.queryByRole("dialog")).toBeNull();
  fireEvent.click(await screen.findByRole("button", { name: "Connect MCP" }));
  expect(await screen.findByRole("dialog")).toBeVisible();
});
