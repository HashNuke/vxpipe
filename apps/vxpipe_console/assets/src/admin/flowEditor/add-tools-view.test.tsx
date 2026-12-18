import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { AddToolsModalView } from "./add-tools-modal";

afterEach(cleanup);

test("MCP selection delegates include-all and exposes the projected submit state", () => {
  const toggleAll = vi.fn();
  render(<AddToolsModalView action="Add tools" path={["tools"]} integration="calendar" label="Calendar"
    selectedCount={0} canToggleAll allChecked={false} toggleAll={toggleAll} mcpAvailable
    readOnly={false} canSave={false} search="" setSearch={vi.fn()} reset={vi.fn()} onClose={vi.fn()}
    submit={vi.fn()} picker="Tool list" />);
  fireEvent.click(screen.getByRole("checkbox", { name: "Include all tools" }));
  expect(toggleAll).toHaveBeenCalledOnce();
  expect(screen.getByRole("button", { name: "Add tools" })).toBeDisabled();
});
