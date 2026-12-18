import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { CallInspectionView } from "./CallInspectionApp";

afterEach(cleanup);

test("inspection replaces busy state with an error or the supplied console", () => {
  const { rerender } = render(<CallInspectionView state="loading" />);
  expect(screen.getByRole("main")).toHaveAttribute("aria-busy", "true");
  rerender(<CallInspectionView state="error" message="Unavailable" />);
  expect(screen.getByRole("alert")).toHaveTextContent("Unavailable");
  rerender(<CallInspectionView state="ready" consoleView="Timeline" />);
  expect(screen.getByText("Timeline")).toBeVisible();
});
