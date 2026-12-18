import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { KeypadActionModalView } from "./keypad-action-modal";

afterEach(cleanup);

test("only available digits can be selected and incomplete actions cannot be saved", () => {
  const onDigit = vi.fn();
  render(<KeypadActionModalView entry human={false} editing={false} pressers={["caller"]} presser="caller"
    onPresser={vi.fn()} availableDigits={["1"]} onDigit={onDigit} type="transfer" onType={vi.fn()}
    options={[]} onTarget={vi.fn()} canSave={false} onSave={vi.fn()} onClose={vi.fn()} />);
  expect(screen.getByRole("radio", { name: "2" })).toBeDisabled();
  fireEvent.click(screen.getByRole("radio", { name: "1" }));
  expect(onDigit).toHaveBeenCalledWith("1");
  expect(screen.getByRole("button", { name: "Save" })).toBeDisabled();
});
