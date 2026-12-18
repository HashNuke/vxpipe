import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { ConversationLanguagesView } from "./conversation-languages";

afterEach(cleanup);

test("language badges delegate removal by code and honor read-only settings", () => {
  const onChoose = vi.fn();
  const props = { selected: ["en", "es"], onChoose };
  const { rerender } = render(<ConversationLanguagesView {...props} readOnly={false} />);
  const remove = () => screen.getByRole("button", { name: "Remove Spanish (es)" });
  fireEvent.click(remove());
  expect(onChoose).toHaveBeenCalledWith("es");
  rerender(<ConversationLanguagesView {...props} readOnly />);
  expect(remove()).toBeDisabled();
});
