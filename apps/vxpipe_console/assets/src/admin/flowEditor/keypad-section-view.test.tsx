import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { KeypadSectionView } from "./keypad-section";

afterEach(cleanup);

test("a malformed binding remains removable without exposing an editor", () => {
  const remove = vi.fn();
  render(<KeypadSectionView path={["keypad_actions"]} readOnly={false} canAdd={false} invalid={false}
    invalidPressers={[]} entry human={false} issues={[]} onAdd={vi.fn()}
    rows={[{ key: "9", pressedBy: "caller", remove }]} />);
  expect(screen.getByRole("button", { name: "Add" })).toBeDisabled();
  expect(screen.queryByRole("button", { name: /Edit/ })).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Delete keypad action 9" }));
  expect(remove).toHaveBeenCalledOnce();
});
