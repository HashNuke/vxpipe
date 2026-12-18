import { fireEvent, render, screen } from "@testing-library/react";
import { expect, test, vi } from "vitest";
import { NavigationStatus, TenantFormLoading } from "./NavigationStatus";

test("workspace retry and tenant progress stay distinct from logout feedback", () => {
  const retry = vi.fn();
  const { rerender } = render(<NavigationStatus logoutError unavailable onRetry={retry} />);
  expect(screen.getByText("Logout failed. Try again.")).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Try again" }));
  expect(retry).toHaveBeenCalledOnce();
  rerender(<NavigationStatus logoutError={false} unavailable={false} onRetry={retry} />);
  expect(screen.getByRole("status")).toHaveTextContent("Loading workspace…");
  rerender(<NavigationStatus logoutError={false} unavailable={false} onRetry={retry}>
    <TenantFormLoading resource="permissions" />
  </NavigationStatus>);
  expect(screen.getByRole("status")).toHaveTextContent("Loading permissions…");
});
