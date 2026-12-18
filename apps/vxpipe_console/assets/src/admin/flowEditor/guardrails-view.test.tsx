import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { GuardrailsPanelView } from "./guardrails-panel";
import { QuestionSectionView } from "./guardrail-questions";

afterEach(cleanup);

test("guardrail rows delegate reorder and edit by visible position", () => {
  const onMove = vi.fn();
  const onEdit = vi.fn();
  render(<QuestionSectionView title="Transfers" timing="Before transfer" onMove={onMove} onEdit={onEdit}
    onRemove={vi.fn()} questions={["First?", "Second?"].map(question => ({ question, required_answer: "yes" }))} />);
  fireEvent.click(screen.getByRole("button", { name: "Move question up: Second?" }));
  expect(onMove).toHaveBeenCalledWith(1, -1);
  fireEvent.click(screen.getByRole("button", { name: "Edit question: First?" }));
  expect(onEdit).toHaveBeenCalledWith(0);
});

test("unavailable guardrails keep their explanation and hide add actions", () => {
  render(<GuardrailsPanelView sections={[{ key: "before", title: "Before turn", timing: "Before input",
    unavailable: "No turn boundary", questions: [], onChange: vi.fn() }]} />);
  expect(screen.queryByText("Add question")).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "About Before turn" }));
  expect(screen.getByText("No turn boundary")).toBeVisible();
});
