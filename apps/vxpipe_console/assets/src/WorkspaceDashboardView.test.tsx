import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { WorkspaceDashboardView } from "./admin/navigation/WorkspacePages";

afterEach(cleanup);

test("the dashboard stays hidden while onboarding opens", () => {
  const { rerender } = render(<WorkspaceDashboardView openingOnboarding>Workspace</WorkspaceDashboardView>);
  expect(screen.getByRole("status")).toHaveTextContent("Opening onboarding…");
  expect(screen.queryByText("Workspace")).toBeNull();
  rerender(<WorkspaceDashboardView openingOnboarding={false}>Workspace</WorkspaceDashboardView>);
  expect(screen.getByText("Workspace")).toBeVisible();
});
