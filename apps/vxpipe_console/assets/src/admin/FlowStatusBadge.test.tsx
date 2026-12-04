import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { FlowStatusBadge } from "./FlowStatusBadge";
afterEach(cleanup);

test("list badge uses publication metadata rather than internal save counters", () => {
  const flow = { id: "1", name: "Intake", latestRevision: 12, publishedRevision: 9, publishedVersion: 6, unpublishedChanges: false, callCount: 0, updatedAt: "2026-11-17T12:00:00Z" };
  const { rerender } = render(<FlowStatusBadge flow={flow} />);
  expect(screen.getByText("v6 Published")).toBeVisible();
  expect(screen.queryByText(/Unpublished changes/)).not.toBeInTheDocument();
  rerender(<FlowStatusBadge flow={{ ...flow, unpublishedChanges: true }} />);
  expect(screen.getByText("v6 · Unpublished changes")).toBeVisible();
});
