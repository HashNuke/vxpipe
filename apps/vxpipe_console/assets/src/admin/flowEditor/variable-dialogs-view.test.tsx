import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { VariableModalView } from "./variable-modal";
import { VariableSectionModalView } from "./variable-section-modal";

afterEach(cleanup);

test("variable dialog delegates draft name changes and saving", () => {
  const onName = vi.fn();
  const save = vi.fn();
  render(<VariableModalView path={["field"]} readOnly={false} name="" label="Field"
    schema={{ type: "string" }} required={false} onRequired={vi.fn()} onSchema={vi.fn()}
    onName={onName} save={save} onClose={vi.fn()} returnFocus={vi.fn()} />);
  fireEvent.change(screen.getByLabelText("Name"), { target: { value: "city" } });
  expect(onName).toHaveBeenCalledWith("city");
  fireEvent.click(screen.getByRole("button", { name: "Add variable" }));
  expect(save).toHaveBeenCalledOnce();
});

test("read-only section details retain a close action without saving", () => {
  render(<VariableSectionModalView path={["section"]} name="Contact" readOnly previousName="Contact"
    schema={{ type: "object" }} onSchema={vi.fn()} onName={vi.fn()} save={vi.fn()} onClose={vi.fn()} returnFocus={vi.fn()} />);
  expect(screen.getByLabelText("Section name")).toBeDisabled();
  expect(screen.queryByRole("button", { name: "Save section" })).toBeNull();
  expect(screen.getByRole("heading", { name: "View section" })).toBeVisible();
});
