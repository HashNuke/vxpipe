import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { CreateRoomView } from "./CreateRoomPage";

afterEach(cleanup);

test("the room action is disabled while pending and can retry a failure", () => {
  const create = vi.fn();
  const { rerender } = render(<CreateRoomView creating onCreate={create} />);
  expect(screen.getByRole("button", { name: "Creating room…" })).toBeDisabled();
  rerender(<CreateRoomView creating={false} error="Try again" onCreate={create} />);
  expect(screen.getByRole("alert")).toHaveTextContent("Try again");
  fireEvent.click(screen.getByRole("button", { name: "Create room" }));
  expect(create).toHaveBeenCalledOnce();
});
