import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { DefaultsPanelView } from "./defaults-panel";

afterEach(cleanup);

test("retry uses the displayed call mode and preserves capability order", () => {
  const onSelect = vi.fn();
  render(<DefaultsPanelView mode="llm" onSelect={onSelect} loading={false} error readOnly={false}
    fields={{ text_to_speech: "Voice", model_inference: "Model", speech_to_speech: "Speech", speech_to_text: "Transcript" }}
    decisions="Rules" />);
  fireEvent.click(screen.getByRole("button", { name: "retry loading models" }));
  expect(onSelect).toHaveBeenCalledWith("llm");
  expect(screen.getAllByRole("heading").map(node => node.textContent)).toEqual([
    "Text-to-Speech (TTS)", "LLM", "Speech-to-Speech (STS)", "Speech-to-Text (STT)", "Decisions",
  ]);
});
