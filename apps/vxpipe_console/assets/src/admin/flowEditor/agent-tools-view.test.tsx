import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { AgentToolsPanelView } from "./agent-tools-panel";

afterEach(cleanup);

test("enabled tools show their display labels and delegate edits by saved name", () => {
  const onEdit = vi.fn();
  const remove = vi.fn();
  render(<AgentToolsPanelView participantKey="agent" readOnly={false} onAdd={vi.fn()} onEdit={onEdit} remove={remove}
    rows={[{ name: "slots", title: "Calendar · Search", label: "Calendar · Search", blocking: true }]} />);
  fireEvent.click(screen.getByRole("button", { name: "Edit Calendar · Search" }));
  expect(onEdit).toHaveBeenCalledWith("slots");
  fireEvent.click(screen.getByRole("button", { name: "Remove Calendar · Search" }));
  expect(remove).toHaveBeenCalledWith("slots");
});
