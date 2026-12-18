import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import errors, { ReloadRecovery, RetryRecovery, SourceJson } from "./ErrorPresentation.stories";

vi.mock("./flow-canvas", () => ({ FlowCanvas: () => null }));
afterEach(cleanup);

test("retry resubmits the failed draft through the editor", async () => {
  render(<errors.component {...errors.args} {...RetryRecovery.args} />);
  fireEvent.keyDown(screen.getByRole("button", { name: "More actions" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("menuitem", { name: "Save as draft" }));
  fireEvent.click(await screen.findByRole("button", { name: "Retry" }));
  expect(await screen.findByText("Draft saved")).toBeVisible();
});

test("source recovery opens the editable production JSON dialog", async () => {
  render(<errors.component {...errors.args} {...SourceJson.args} />);
  fireEvent.keyDown(screen.getByRole("button", { name: "More actions" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("menuitem", { name: "JSON editor" }));
  expect(await screen.findByRole("textbox", { name: "Flow JSON" })).not.toHaveAttribute("readonly");
  expect(screen.getByRole("button", { name: "Apply JSON" })).toBeVisible();
});

test("saving after a conflict advances beyond the reloaded published revision", async () => {
  render(<errors.component {...errors.args} {...ReloadRecovery.args} />);
  const click = (name: string) => fireEvent.click(screen.getByRole("button", { name }));
  const save = async () => {
    fireEvent.keyDown(screen.getByRole("button", { name: "More actions" }), { key: "ArrowDown" });
    fireEvent.click(await screen.findByRole("menuitem", { name: "Save as draft" }));
  };
  await save();
  fireEvent.click(await screen.findByRole("button", { name: "Reload" }));
  await screen.findByText("New Patient Appointment Intake", { selector: "h1" });
  click("Publish");
  await screen.findByRole("button", { name: "v4 Published" });
  click("Edit flow name");
  fireEvent.change(screen.getByRole("textbox", { name: "Flow name" }), { target: { value: "New name" } });
  click("Save name");
  await save();
  await screen.findByText("Draft saved");
  expect(screen.getByRole("button", { name: "v4 · Unpublished changes" })).toBeVisible();
});
