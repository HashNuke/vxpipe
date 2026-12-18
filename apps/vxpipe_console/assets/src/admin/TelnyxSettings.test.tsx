import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { SipLoginList, TelnyxSettings } from "./TelnyxSettings";

afterEach(cleanup);

test("the list renders supplied actions and a blocked removal without requiring a session", () => {
  const edit = vi.fn();
  render(<SipLoginList rows={[{ id: "desk", label: "Desk", flows: 2, onEdit: edit, removal: "in-use" }]}
    onClose={vi.fn()} />);
  expect(screen.getByRole("button", { name: "Remove Desk" })).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Edit Desk" }));
  expect(edit).toHaveBeenCalledOnce();
  expect(screen.queryByText("Add credentials")).toBeNull();
});

test("in-use logins cannot be removed and duplicate names never reach the save action", () => {
  const onChange = vi.fn();
  render(<TelnyxSettings settings={{ logins: [{ id: "desk", username: "Desk", flows: 2 }], onChange }}
    onClose={vi.fn()}>General</TelnyxSettings>);
  fireEvent.mouseDown(screen.getByRole("tab", { name: "SIP credentials" }), { button: 0 });
  expect(screen.getByRole("button", { name: "Remove Desk" })).toBeDisabled();
  fireEvent.click(screen.getByText("Add credentials"));
  fireEvent.change(screen.getByLabelText("SIP username"), { target: { value: " Desk " } });
  fireEvent.change(screen.getByLabelText("SIP password"), { target: { value: "sample-input" } });
  fireEvent.click(screen.getByText("Save credentials"));
  expect(screen.getByRole("alert")).toHaveTextContent("This SIP username is already saved.");
  expect(onChange).not.toHaveBeenCalled();
});
