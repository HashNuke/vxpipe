import { fireEvent, render, screen } from "@testing-library/react";
import { expect, test, vi } from "vitest";
import { OAuthRecoveryNotice } from "./OAuthRecoveryNotice";

test("recovery can retry independently when the dialog already shows the notice", () => {
  const retry = vi.fn();
  const { rerender } = render(<OAuthRecoveryNotice notice={null} onRetry={retry} />);
  expect(screen.queryByRole("status")).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Retry recovery" }));
  expect(retry).toHaveBeenCalledOnce();
  rerender(<OAuthRecoveryNotice notice="Recovered" />);
  expect(screen.getByRole("status")).toHaveTextContent("Recovered");
  expect(screen.queryByRole("button")).toBeNull();
});
