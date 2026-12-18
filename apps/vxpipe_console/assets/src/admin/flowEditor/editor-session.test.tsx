import { render, screen } from "@testing-library/react";
import { expect, test } from "vitest";
import { EditorSessionExpired } from "./editor-page-state";

test("expired editor sessions offer the supplied sign-in destination", () => {
  render(<EditorSessionExpired loginHref="/login" />);
  expect(screen.getByRole("link", { name: "Sign in to open the editor" })).toHaveAttribute("href", "/login");
});
