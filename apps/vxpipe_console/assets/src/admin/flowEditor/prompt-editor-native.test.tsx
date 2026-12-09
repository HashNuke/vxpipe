import { expect, test } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach } from "vitest";
import { useState } from "react";
import { PromptEditor } from "./prompt-editor";
import type { PromptMention } from "./types";

afterEach(cleanup);

function NativeHarness({
  initial = "Say @Desk!",
  initialMentions = [{ start: 4, end: 9, text: "@Desk", kind: "participant", participant_ref: "p5" } as PromptMention],
  onCommitSpy,
}: {
  initial?: string;
  initialMentions?: PromptMention[];
  onCommitSpy?: (prompt: string, mentions: PromptMention[]) => void;
}) {
  const [value, setValue] = useState(initial);
  const [mentions, setMentions] = useState<PromptMention[]>(initialMentions);
  return (
    <>
      <PromptEditor
        value={value}
        mentions={mentions}
        readOnly={false}
        onCommit={(p, n) => {
          onCommitSpy?.(p, n);
          setValue(p);
          setMentions(n);
        }}
        transferOptions={[{ ref: "p5", label: "Desk" }]}
        variableOptions={[]}
        getDisplayLabel={(m) => m.text}
      />
      <output data-testid="prompt">{value}</output>
      <output data-testid="mentions">{JSON.stringify(mentions)}</output>
    </>
  );
}

const storedPrompt = () => (screen.getByTestId("prompt") as HTMLElement).textContent!;
const storedMentions = (): PromptMention[] => JSON.parse((screen.getByTestId("mentions") as HTMLElement).textContent!);
const box = () => screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;

test("native paste of identical plain @Desk over bound @Desk detaches without changing text", () => {
  render(<NativeHarness />);
  const input = box();
  expect(input.value).toBe("Say @Desk!");
  expect(storedMentions()).toHaveLength(1);
  input.focus();
  input.setSelectionRange(4, 9);
  fireEvent(input, new InputEvent("beforeinput", { bubbles: true, cancelable: true, inputType: "insertFromPaste", data: "@Desk" } as InputEventInit));
  // Browser fires input even though the visible string is identical; React suppresses onChange.
  fireEvent(input, new InputEvent("input", { bubbles: true, cancelable: true, inputType: "insertFromPaste", data: "@Desk" } as InputEventInit));
  expect(storedPrompt()).toBe("Say @Desk!");
  expect(storedMentions()).toEqual([]);
});

test("identical same-display replacement commits exactly once", () => {
  const commits: Array<{ prompt: string; mentions: PromptMention[] }> = [];
  render(<NativeHarness onCommitSpy={(p, n) => commits.push({ prompt: p, mentions: n })} />);
  const input = box();
  input.focus();
  input.setSelectionRange(4, 9);
  fireEvent(input, new InputEvent("beforeinput", { bubbles: true, cancelable: true, inputType: "insertFromPaste", data: "@Desk" } as InputEventInit));
  fireEvent(input, new InputEvent("input", { bubbles: true, cancelable: true, inputType: "insertFromPaste", data: "@Desk" } as InputEventInit));
  // If React later delivers a suppressed-then-redelivered change with the same string, it must not double-commit.
  fireEvent.change(input, { target: { value: "Say @Desk!" } });
  expect(storedMentions()).toEqual([]);
  expect(commits).toHaveLength(1);
});

test("textarea shows LF while stored source keeps CRLF and binding", () => {
  render(
    <NativeHarness
      initial={"Hi\r\n@Desk!"}
      initialMentions={[{ start: 4, end: 9, text: "@Desk", kind: "participant", participant_ref: "p5" }]}
    />,
  );
  expect(box().value).toBe("Hi\n@Desk!");
  expect(storedPrompt()).toBe("Hi\r\n@Desk!");
  expect(storedMentions()).toEqual([expect.objectContaining({ start: 4, end: 9, text: "@Desk" })]);
});

test("typing at the end preserves CRLF and binding with accurate caret", () => {
  render(
    <NativeHarness
      initial={"Hi\r\n@Desk!"}
      initialMentions={[{ start: 4, end: 9, text: "@Desk", kind: "participant", participant_ref: "p5" }]}
    />,
  );
  const input = box();
  expect(input.value).toBe("Hi\n@Desk!");
  input.focus();
  input.setSelectionRange(9, 9);
  fireEvent(input, new InputEvent("beforeinput", { bubbles: true, cancelable: true, inputType: "insertText", data: "?" } as InputEventInit));
  fireEvent.change(input, { target: { value: "Hi\n@Desk!?" } });
  expect(storedPrompt()).toBe("Hi\r\n@Desk!?");
  expect(storedMentions()).toEqual([expect.objectContaining({ start: 4, end: 9, text: "@Desk" })]);
  expect(input.selectionStart).toBe("Hi\n@Desk!?".length);
});

test("deleting the final bang preserves CRLF and binding", () => {
  render(
    <NativeHarness
      initial={"Hi\r\n@Desk!"}
      initialMentions={[{ start: 4, end: 9, text: "@Desk", kind: "participant", participant_ref: "p5" }]}
    />,
  );
  const input = box();
  input.focus();
  input.setSelectionRange(9, 9);
  fireEvent(input, new InputEvent("beforeinput", { bubbles: true, cancelable: true, inputType: "deleteContentBackward" } as InputEventInit));
  fireEvent.change(input, { target: { value: "Hi\n@Desk" } });
  expect(storedPrompt()).toBe("Hi\r\n@Desk");
  expect(storedMentions()).toEqual([expect.objectContaining({ start: 4, end: 9, text: "@Desk" })]);
});

test("typing on either side of the CRLF preserves the pair and shifts the binding", () => {
  render(
    <NativeHarness
      initial={"Hi\r\n@Desk!"}
      initialMentions={[{ start: 4, end: 9, text: "@Desk", kind: "participant", participant_ref: "p5" }]}
    />,
  );
  const input = box();
  // Insert before the newline (normalized offset 2 -> source offset 2).
  input.focus();
  input.setSelectionRange(2, 2);
  fireEvent(input, new InputEvent("beforeinput", { bubbles: true, cancelable: true, inputType: "insertText", data: "X" } as InputEventInit));
  fireEvent.change(input, { target: { value: "HiX\n@Desk!" } });
  expect(storedPrompt()).toBe("HiX\r\n@Desk!");
  expect(storedMentions()).toEqual([expect.objectContaining({ start: 5, end: 10, text: "@Desk" })]);

  // Insert after the newline (now normalized offset 4 -> source offset 5).
  const after = box();
  after.focus();
  after.setSelectionRange(4, 4);
  fireEvent(after, new InputEvent("beforeinput", { bubbles: true, cancelable: true, inputType: "insertText", data: "Y" } as InputEventInit));
  fireEvent.change(after, { target: { value: "HiX\nY@Desk!" } });
  expect(storedPrompt()).toBe("HiX\r\nY@Desk!");
  expect(storedMentions()).toEqual([expect.objectContaining({ start: 6, end: 11, text: "@Desk" })]);
});

test("toolbar insertion on either side of the CRLF preserves line endings", () => {
  render(
    <NativeHarness
      initial={"Hi\r\nok!"}
      initialMentions={[]}
    />,
  );
  const input = box();
  expect(input.value).toBe("Hi\nok!");
  // Insert after the newline.
  input.focus();
  input.setSelectionRange(3, 3);
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  fireEvent.mouseDown(screen.getByRole("option", { name: "@Desk" }));
  expect(storedPrompt()).toBe("Hi\r\n@participant:p5 ok!");
  expect(storedMentions()).toEqual([expect.objectContaining({ text: "@participant:p5", participant_ref: "p5" })]);
  expect(box().value).toBe("Hi\n@participant:p5 ok!");
});

test("lone CR is shown as LF but stored as authored", () => {
  render(
    <NativeHarness
      initial={"Hi\r@Desk!"}
      initialMentions={[{ start: 3, end: 8, text: "@Desk", kind: "participant", participant_ref: "p5" }]}
    />,
  );
  expect(box().value).toBe("Hi\n@Desk!");
  const input = box();
  input.focus();
  input.setSelectionRange(9, 9);
  fireEvent(input, new InputEvent("beforeinput", { bubbles: true, cancelable: true, inputType: "insertText", data: "?" } as InputEventInit));
  fireEvent.change(input, { target: { value: "Hi\n@Desk!?" } });
  expect(storedPrompt()).toBe("Hi\r@Desk!?");
  expect(storedMentions()).toEqual([expect.objectContaining({ start: 3, end: 8, text: "@Desk" })]);
});
