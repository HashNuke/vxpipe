import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { PlaygroundSessionView } from "./PlaygroundApp";

afterEach(cleanup);

test("only sessions with a transfer destination expose the desk link", () => {
  const { rerender } = render(<PlaygroundSessionView>Console</PlaygroundSessionView>);
  expect(screen.queryByRole("navigation")).toBeNull();
  rerender(<PlaygroundSessionView transferHref="/desk">Console</PlaygroundSessionView>);
  const link = screen.getByRole("link", { name: "Open transfer desk" });
  expect(link).toHaveAttribute("href", "/desk");
  expect(link).toHaveAttribute("rel", "noreferrer");
});
