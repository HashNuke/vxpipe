import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { AdvancedPanelView } from "./advanced-panel";

afterEach(cleanup);

test("advanced settings convert fractional seconds and delegate clearing the timeout", () => {
  const changeDuration = vi.fn();
  const changeTimeout = vi.fn();
  render(<AdvancedPanelView schema="20261128.01" visibility="hidden" duration={1250} timeout={10000}
    readOnly={false} onVisibility={vi.fn()} onDuration={changeDuration} onTimeout={changeTimeout} />);
  const duration = screen.getByRole("spinbutton", { name: "Max call duration (seconds)" });
  expect(duration).toHaveValue(1.25);
  fireEvent.change(duration, { target: { value: "2.125" } });
  expect(changeDuration).toHaveBeenCalledWith(2125);
  fireEvent.change(screen.getByRole("spinbutton", { name: "Transfer attempt timeout (seconds)" }), { target: { value: "" } });
  expect(changeTimeout).toHaveBeenCalledWith(undefined);
});
