import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { TransferDeskView } from "./TransferPage";

afterEach(cleanup);

test("the desk shows the projected action, destination status and control history", () => {
  const accept = vi.fn();
  const disconnect = vi.fn();
  const events = [{ id: 1, label: "Briefing received" }];
  const { rerender } = render(<TransferDeskView phase="ready" status="Ready to accept transfer"
    action={{ kind: "accept", disabled: false, run: accept }} events={events} />);
  fireEvent.click(screen.getByRole("button", { name: "Accept transfer" }));
  expect(accept).toHaveBeenCalledOnce();
  rerender(<TransferDeskView phase="closed" status="Connection interrupted"
    action={{ kind: "disconnect", run: disconnect }} events={events} />);
  expect(screen.getByRole("status")).toHaveTextContent("Connection interrupted");
  expect(screen.getByRole("listitem")).toHaveTextContent("Briefing received");
  fireEvent.click(screen.getByRole("button", { name: "Disconnect" }));
  expect(disconnect).toHaveBeenCalledOnce();
});
