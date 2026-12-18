import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { AccessLoading, InstallationStatus, LogoutError } from "./AccessStatus";

afterEach(cleanup);

test("route notices keep installation and member progress distinct from logout errors", () => {
  const { rerender } = render(<InstallationStatus unavailable />);
  expect(screen.getByRole("status")).toHaveTextContent("Installation settings could not be loaded.");
  rerender(<AccessLoading statusLabel="Loading user…" />);
  expect(screen.getByRole("status")).toHaveTextContent("Loading user…");
  rerender(<LogoutError message="Try signing out again" />);
  expect(screen.getByText("Try signing out again")).toBeVisible();
});
