import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { TelnyxLoadView } from "./admin/TelnyxConnectionModal";

afterEach(cleanup);

test("failed settings delegate retry and application selection uses the saved ID", () => {
  const retry = vi.fn();
  const select = vi.fn();
  const { rerender } = render(<TelnyxLoadView state="loading" message="Unavailable" retry={retry} onClose={vi.fn()} />);
  fireEvent.click(screen.getByRole("button", { name: "Retry" }));
  expect(retry).toHaveBeenCalledOnce();
  rerender(<TelnyxLoadView state="selection" applications={[{ id: "a1", name: "Desk" }]} select={select} onClose={vi.fn()} />);
  fireEvent.click(screen.getByRole("button", { name: "Desk" }));
  expect(select).toHaveBeenCalledWith("a1");
});
