import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { AgentTransfersPanelView } from "./agent-transfers-panel";

afterEach(cleanup);

test("transfers can remove a missing target and search by participant key", () => {
  const onTransfer = vi.fn();
  render(<AgentTransfersPanelView participantKey="agent" readOnly={false} onTransfer={onTransfer}
    transfers={[{ key: "old", name: "Former", missing: true }]}
    destinations={[{ key: "abc", name: "Desk", isAgent: false }]} />);
  expect(screen.getByText("Missing participant")).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Remove transfer to Former" }));
  expect(onTransfer).toHaveBeenCalledWith("old", false);
  fireEvent.click(screen.getByRole("button", { name: "Add destination" }));
  fireEvent.change(screen.getByLabelText("Search destinations"), { target: { value: "ABC" } });
  fireEvent.click(screen.getByRole("button", { name: "Add Desk" }));
  expect(onTransfer).toHaveBeenCalledWith("abc", true);
});
