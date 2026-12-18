import { fireEvent, render, screen } from "@testing-library/react";
import { expect, test, vi } from "vitest";
import { ComposerView } from "../src/Composer.js";

test("the composer sends a trimmed draft on Enter and retains it during a retry", () => {
  const send = vi.fn();
  const change = vi.fn();
  const props = { disabled: false, draft: "  hello ", onChange: change, onSend: send };
  const { rerender } = render(<ComposerView {...props} pending={false} />);
  const input = screen.getByRole("textbox", { name: "Message" });
  fireEvent.keyDown(input, { key: "Enter", shiftKey: true });
  expect(send).not.toHaveBeenCalled();
  fireEvent.keyDown(input, { key: "Enter" });
  expect(send).toHaveBeenCalledWith("hello");
  rerender(<ComposerView {...props} pending error="Retry" />);
  expect(input).toHaveValue("  hello ");
  expect(input).toBeDisabled();
  expect(screen.getByRole("alert")).toHaveTextContent("Retry");
});
