import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { AgentPromptPanelView } from "./agent-prompt-panel";

afterEach(cleanup);

test("fixed first-message edits are separate from prompt commits", () => {
  const onText = vi.fn();
  const onCommit = vi.fn();
  render(<AgentPromptPanelView participantKey="agent" readOnly={false} mode="fixed_text" firstText="Hello"
    outgoingHandler={false} onMode={vi.fn()} onText={onText}
    prompt={{ value: "Prompt", mentions: [], transferOptions: [], variableOptions: [], onCommit }} />);
  fireEvent.change(screen.getByRole("textbox", { name: "First message text" }), { target: { value: "Welcome" } });
  expect(onText).toHaveBeenCalledWith("Welcome");
  expect(onCommit).not.toHaveBeenCalled();
});
