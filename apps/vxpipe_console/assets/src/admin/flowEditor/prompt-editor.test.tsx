import { expect, test } from "vitest";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach } from "vitest";
import { useState } from "react";
import { AgentPromptPanel } from "./agent-prompt-panel";
import { PromptEditor } from "./prompt-editor";
import type { PromptMention } from "./types";

afterEach(cleanup);

function Harness({ initial = "Hello. ", initialMentions = [] as PromptMention[] }: { initial?: string; initialMentions?: PromptMention[] }) {
  const [value, setValue] = useState(initial);
  const [mentions, setMentions] = useState<PromptMention[]>(initialMentions);
  return (
    <>
      <PromptEditor value={value} mentions={mentions} readOnly={false}
        onCommit={(prompt, next) => { setValue(prompt); setMentions(next); }}
        transferOptions={[{ ref: "p5", label: "Billing desk" }]}
        variableOptions={[{ section: "case", field: "status" }]}
        getDisplayLabel={(mention) => mention.kind === "participant" ? "@Billing desk" : mention.text} />
      <output data-testid="prompt">{value}</output>
      <output data-testid="mentions">{JSON.stringify(mentions)}</output>
    </>
  );
}

const prompt = () => (screen.getByTestId("prompt") as HTMLElement).textContent!;
const storedMentions = (): PromptMention[] => JSON.parse((screen.getByTestId("mentions") as HTMLElement).textContent!);

test("editor keeps the 10-row footprint with @ and braces buttons and no toolbar", () => {
  render(<Harness />);
  expect(screen.getByRole("textbox", { name: "Prompt" })).toHaveAttribute("rows", "10");
  expect(screen.getByRole("button", { name: "Insert transfer mention" })).toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Insert variable" })).toBeInTheDocument();
  expect(screen.queryByRole("toolbar", { name: /format/i })).not.toBeInTheDocument();
  expect(screen.queryByRole("button", { name: /bold/i })).not.toBeInTheDocument();
});

test("typing @ opens the transfer picker but typing the name never binds without selection", () => {
  render(<Harness />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  fireEvent.change(box, { target: { value: "Transfer to @Bill" } });
  box.setSelectionRange("Transfer to @Bill".length, "Transfer to @Bill".length);
  fireEvent.select(box);
  expect(screen.getByRole("listbox", { name: "Transfer destinations" })).toBeInTheDocument();
  expect(prompt()).toBe("Transfer to @Bill");
  expect(storedMentions()).toEqual([]);
});

test("an email address never opens the participant picker", () => {
  render(<Harness />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  fireEvent.change(box, { target: { value: "Write to support@example.com for help" } });
  box.setSelectionRange("Write to support@example".length, "Write to support@example".length);
  fireEvent.select(box);
  expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
});

test("selecting a destination binds that occurrence", () => {
  render(<Harness />);
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  fireEvent.mouseDown(screen.getByRole("option", { name: /billing desk/i }));
  // Release React's select-plugin mouseDown flag so later tests observe onSelect.
  fireEvent.mouseUp(screen.getByRole("textbox", { name: "Prompt" }));
  // New selections store the qualified token; the editor shows the label.
  expect(prompt()).toContain("@participant:p5");
  expect(storedMentions()).toEqual([expect.objectContaining({ kind: "participant", syntax: "qualified", participant_ref: "p5", text: "@participant:p5" })]);
  expect((screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement).value).toContain("@Billing desk");
});

test("a complete variable reference binds automatically when typed", () => {
  render(<Harness />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  fireEvent.change(box, { target: { value: "Hello. {{case.status}}" } });
  expect(storedMentions()).toEqual([expect.objectContaining({ kind: "variable", section: "case", field: "status" })]);
});

test("markdown is preserved byte-for-byte on unrelated edits", () => {
  render(<Harness initial="## Escalation\n\nIf **{{case.status}}** stays.\n" initialMentions={[]} />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  fireEvent.change(box, { target: { value: "## Escalation!\n\nIf **{{case.status}}** stays.\n" } });
  expect(prompt()).toBe("## Escalation!\n\nIf **{{case.status}}** stays.\n");
});

test("a participant rename updates the highlight while the saved prompt stays intact", () => {
  const stored: PromptMention[] = [{ start: 12, end: 16, text: "@Old", kind: "participant", participant_ref: "p5" }];
  function RenameHarness() {
    const [val, setVal] = useState("Transfer to @Old.");
    const [men, setMen] = useState<PromptMention[]>(stored);
    return (
      <>
        <PromptEditor value={val} mentions={men} readOnly={false} onCommit={(p, n) => { setVal(p); setMen(n); }}
          transferOptions={[{ ref: "p5", label: "Billing desk" }]} variableOptions={[]}
          getDisplayLabel={() => "@Billing desk"} />
        <output data-testid="source">{val}</output>
      </>
    );
  }
  const view = render(<RenameHarness />);
  // DOM value, caret and clipboard are in visible label coordinates.
  expect(screen.getByRole("textbox", { name: "Prompt" })).toHaveValue("Transfer to @Billing desk.");
  expect(view.container.textContent).toContain("@Billing desk");
  expect(screen.getByTestId("source").textContent).toBe("Transfer to @Old.");
});

test("the participant picker excludes the outgoing call recipient even in a stale transfer list", () => {
  render(<AgentPromptPanel participantKey="p1" document={{ readOnly: false, flowDefinition: {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    call_variables: { sections: { constructor: { schema: { type: "object" as const, properties: { secret: { type: "string" as const } } } } } },
    outgoing_call: { callee: "p2", handled_by: "p1" },
    participants: {
      p1: { type: "agent", prompt: "Help.", transfers: ["p2", "p3"] },
      p2: { type: "human", name: "Customer", connection: { service: "phone", mode: "dial" } },
      p3: { type: "agent", name: "Billing", prompt: "Help with billing." },
    },
  } }} onChange={() => {}} />);
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  expect(screen.getByRole("option", { name: /Billing/ })).toBeVisible();
  expect(screen.queryByRole("option", { name: /Customer/ })).not.toBeInTheDocument();
});

test("a removed prototype-named reference preserves its authored mention label", () => {
  render(<AgentPromptPanel participantKey="p1" document={{ readOnly: false, flowDefinition: {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    participants: {
      p1: { type: "agent", prompt: "Call @Desk.", prompt_mentions: [
        { start: 5, end: 10, text: "@Desk", kind: "participant", participant_ref: "constructor" },
      ] },
    },
  } }} onChange={() => {}} />);
  // The legacy authored label survives; the mirror paints the icon over "@".
  expect(screen.getByRole("textbox", { name: "Prompt" })).toHaveValue("Call @Desk.");
  expect(screen.getByText("Desk")).toBeInTheDocument();
});

test("clicking the toolbar in the middle of Help inserts at the caret without deleting the next character", () => {
  render(<Harness initial="Help" />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  box.setSelectionRange(2, 2);
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  expect(box.selectionStart).toBe(2);
  fireEvent.mouseDown(screen.getByRole("option", { name: "@Billing desk" }));
  expect(prompt()).toBe("He @participant:p5 lp");
  expect(storedMentions()).toEqual([expect.objectContaining({ kind: "participant", syntax: "qualified", participant_ref: "p5", text: "@participant:p5" })]);
  expect(box.value).toBe("He @Billing desk lp");
});

test("transfer options never display the internal ref", () => {
  render(<Harness initial="Help" />);
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  const option = screen.getByRole("option", { name: "@Billing desk" });
  // Rows show icon plus name only; the accessible name preserves the @.
  expect(option.textContent).toBe("Billing desk");
  expect(option.textContent).not.toContain("p5");
});

test("there is one unified listbox anchored near the caret", () => {
  render(<Harness initial="Help" />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  fireEvent.change(box, { target: { value: "He @Bi" } });
  box.setSelectionRange(6, 6);
  fireEvent.select(box);
  const lists = screen.getAllByRole("listbox");
  expect(lists).toHaveLength(1);
  expect(lists[0]).toHaveAttribute("aria-label", "Transfer destinations");
});

test("names with spaces keep the picker open", () => {
  render(<Harness initial="Help" />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  fireEvent.change(box, { target: { value: "Transfer to @Billing desk" } });
  box.setSelectionRange("Transfer to @Billing desk".length, "Transfer to @Billing desk".length);
  fireEvent.select(box);
  expect(screen.getByRole("listbox", { name: "Transfer destinations" })).toBeInTheDocument();
  expect(screen.getByRole("option", { name: "@Billing desk" })).toBeInTheDocument();
});

test("a stale occurrence offers a usable action to keep it as literal prose", () => {
  const stale: PromptMention[] = [{ start: 12, end: 16, text: "@Old", kind: "participant", participant_ref: "gone" }];
  function StaleHarness() {
    const [val, setVal] = useState("Transfer to @Old.");
    const [men, setMen] = useState<PromptMention[]>(stale);
    return (
      <PromptEditor value={val} mentions={men} readOnly={false} onCommit={(p, n) => { setVal(p); setMen(n); }}
        transferOptions={[{ ref: "p5", label: "Billing desk" }]} variableOptions={[]}
        getDisplayLabel={(m) => (m.kind === "participant" && m.participant_ref === "gone" ? "@Old" : m.text)} />
    );
  }
  render(<StaleHarness />);
  const keep = screen.getByRole("button", { name: "Keep as plain text" });
  fireEvent.click(keep);
  expect(screen.queryByRole("button", { name: "Keep as plain text" })).not.toBeInTheDocument();
});

test("undo restores both text and mention metadata", () => {
  render(<Harness initial="Help" />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  box.setSelectionRange(4, 4);
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  fireEvent.mouseDown(screen.getByRole("option", { name: "@Billing desk" }));
  expect(prompt()).toContain("@participant:p5");
  expect(storedMentions()).toHaveLength(1);
  fireEvent.keyDown(box, { key: "z", ctrlKey: true });
  expect(prompt()).toBe("Help");
  expect(storedMentions()).toEqual([]);
});

test("deleting the first of two identical labels leaves the second as literal prose", () => {
  render(<Harness initial="@Billing desk @Billing desk" initialMentions={[{
    start: 0, end: 13, text: "@Billing desk", kind: "participant", participant_ref: "p5",
  }]} />);
  const input = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  input.setSelectionRange(0, 14);
  fireEvent(input, new InputEvent("beforeinput", { bubbles: true, inputType: "deleteContentBackward" }));
  fireEvent.change(input, { target: { value: "@Billing desk", selectionStart: 0, selectionEnd: 0 } });
  expect(prompt()).toBe("@Billing desk");
  expect(storedMentions()).toEqual([]);
});

test("an edit following a renamed participant keeps the authored source even without beforeinput", () => {
  render(<Harness initial="Say @Desk now!" initialMentions={[{
    start: 4, end: 9, text: "@Desk", kind: "participant", participant_ref: "p5",
  }]} />);
  const input = screen.getByRole("textbox", { name: "Prompt" });
  fireEvent.change(input, { target: { value: "Say @Billing desk now" } });
  expect(prompt()).toBe("Say @Desk now");
  expect(storedMentions()).toEqual([expect.objectContaining({ text: "@Desk", participant_ref: "p5" })]);
});

test("the picker stays closed on an already-bound occurrence", () => {
  render(<Harness initial="Talk to @Billing desk." initialMentions={[{
    start: 8, end: 21, text: "@Billing desk", kind: "participant", participant_ref: "p5",
  }]} />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  // Caret right after the bound label reuses the bound "@" but must not reopen.
  box.setSelectionRange("Talk to @Billing desk".length, "Talk to @Billing desk".length);
  fireEvent.select(box);
  expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
});

test("an unmatched multiword query keeps the empty list open until dismissed", () => {
  render(<Harness initial="Help" />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  fireEvent.change(box, { target: { value: "note @nobody here xyz" } });
  box.setSelectionRange("note @nobody here xyz".length, "note @nobody here xyz".length);
  fireEvent.select(box);
  expect(screen.getByRole("listbox")).toHaveTextContent("No agents or tools match");
});

test("Enter with zero suggestions does not swallow the newline", () => {
  function EmptyHarness() {
    const [value, setValue] = useState("Hi ");
    const [mentions, setMentions] = useState<PromptMention[]>([]);
    return (
      <>
        <PromptEditor value={value} mentions={mentions} readOnly={false}
          onCommit={(p, n) => { setValue(p); setMentions(n); }}
          transferOptions={[]} variableOptions={[]}
          getDisplayLabel={(m) => m.text} />
        <output data-testid="prompt">{value}</output>
      </>
    );
  }
  render(<EmptyHarness />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  fireEvent.change(box, { target: { value: "Hi @zzz", selectionStart: 7, selectionEnd: 7 } });
  // Empty transfer list with a spaceless query shows the empty message.
  expect(screen.getByRole("listbox")).toBeInTheDocument();
  expect(fireEvent.keyDown(box, { key: "Enter" })).toBe(true);
  fireEvent.change(box, { target: { value: "Hi @zzz\n" } });
  expect(screen.getByTestId("prompt")).toHaveTextContent("Hi @zzz");
  expect(box.value).toBe("Hi @zzz\n");
});

test("toolbar insertion inside inline code shows a disabled message and binds nothing", () => {
  render(<Harness initial="See `@code` end" />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  box.setSelectionRange(6, 6);
  fireEvent.select(box);
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  expect(screen.getByRole("listbox")).toBeInTheDocument();
  expect(screen.getByText("Mentions are not available inside code.")).toBeInTheDocument();
  expect(screen.queryByRole("option")).not.toBeInTheDocument();
  fireEvent.keyDown(box, { key: "Enter" });
  expect(prompt()).toBe("See `@code` end");
  expect(storedMentions()).toEqual([]);
});

test("textbox exposes listbox wiring with option ids and clamped anchor", () => {
  render(<Harness initial="Help" />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  fireEvent.change(box, { target: { value: "He @Bi" } });
  box.setSelectionRange(6, 6);
  fireEvent.select(box);
  const listbox = screen.getByRole("listbox", { name: "Transfer destinations" });
  expect(box.getAttribute("aria-controls")).toBe(listbox.getAttribute("id"));
  expect(box.getAttribute("aria-expanded")).toBe("true");
  const option = screen.getByRole("option", { name: "@Billing desk" });
  expect(option.getAttribute("id")).toBeTruthy();
  expect(box.getAttribute("aria-activedescendant")).toBe(option.getAttribute("id"));
  const left = (listbox as HTMLElement).style.left;
  expect(left).not.toBe("");
  expect(Number.parseFloat(left)).toBeGreaterThanOrEqual(0);
});

test("raw source stays authored while the visible snapshot shows the renamed label", () => {
  render(<Harness initial="Say @Desk now!" initialMentions={[{
    start: 4, end: 9, text: "@Desk", kind: "participant", participant_ref: "p5",
  }]} />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  // Clipboard and caret work in visible label coordinates.
  expect(box.value).toBe("Say @Billing desk now!");
  expect(prompt()).toBe("Say @Desk now!");
});

test("typing then undo and redo restores both snapshots", () => {
  render(<Harness initial="Hello" />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  fireEvent.change(box, { target: { value: "Hellox" } });
  expect(prompt()).toBe("Hellox");
  fireEvent.keyDown(box, { key: "z", ctrlKey: true });
  expect(prompt()).toBe("Hello");
  fireEvent.keyDown(box, { key: "y", ctrlKey: true });
  expect(prompt()).toBe("Hellox");
});

test("a cloned empty mentions array does not create a duplicate history entry", () => {
  function CloneHarness() {
    const [value, setValue] = useState("Hello");
    const [mentions, setMentions] = useState<PromptMention[]>([]);
    return (
      <>
        <button type="button" onClick={() => setMentions([...mentions])}>reclone</button>
        <PromptEditor value={value} mentions={mentions} readOnly={false}
          onCommit={(p, n) => { setValue(p); setMentions(n); }}
          transferOptions={[{ ref: "p5", label: "Billing desk" }]} variableOptions={[]}
          getDisplayLabel={(m) => m.text} />
        <output data-testid="prompt">{value}</output>
      </>
    );
  }
  render(<CloneHarness />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  fireEvent.change(box, { target: { value: "Hellox" } });
  expect((screen.getByTestId("prompt") as HTMLElement).textContent!).toBe("Hellox");
  fireEvent.click(screen.getByRole("button", { name: "reclone" }));
  fireEvent.keyDown(box, { key: "z", ctrlKey: true });
  expect((screen.getByTestId("prompt") as HTMLElement).textContent!).toBe("Hello");
});

test("IME composition keeps the transfer picker available on commit", () => {
  render(<Harness initial="Help" />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  fireEvent.compositionStart(box);
  fireEvent.change(box, { target: { value: "Transfer to @Billing desk" } });
  box.setSelectionRange("Transfer to @Billing desk".length, "Transfer to @Billing desk".length);
  fireEvent.compositionEnd(box, { target: { value: "Transfer to @Billing desk" } });
  expect(screen.getByRole("listbox", { name: "Transfer destinations" })).toBeInTheDocument();
});

test("a composing variable binds only when the input method commits it", () => {
  render(<Harness initial="" />);
  const field = screen.getByRole("textbox", { name: "Prompt" });
  fireEvent.compositionStart(field);
  fireEvent.change(field, { target: { value: "{{case.status}}" } });
  expect(storedMentions()).toEqual([]);
  expect(prompt()).toBe("");
  fireEvent.compositionEnd(field, { data: "{{case.status}}" });
  expect(prompt()).toBe("{{case.status}}");
  expect(storedMentions()).toEqual([expect.objectContaining({ kind: "variable", section: "case", field: "status" })]);
});

test("moving focus away dismisses the prompt picker", () => {
  render(<><Harness /><input aria-label="Following field" /></>);
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  expect(screen.getByRole("listbox")).toBeVisible();
  fireEvent.focusIn(screen.getByRole("textbox", { name: "Following field" }));
  expect(screen.queryByRole("listbox")).toBeNull();
});

test("the picker portals inside the containing dialog so sheet options stay tappable", () => {
  render(
    <div role="dialog" aria-label="Edit step">
      <Harness initial="Help" />
    </div>,
  );
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  const listbox = screen.getByRole("listbox", { name: "Transfer destinations" });
  const dialog = screen.getByRole("dialog", { name: "Edit step" });
  expect(dialog.contains(listbox)).toBe(true);
  // Keyboard and pointer affordances survive the dialog portal.
  expect(listbox).toBeVisible();
  expect(screen.getByRole("option", { name: "@Billing desk" })).toBeInTheDocument();
  expect(screen.getByRole("textbox", { name: "Prompt" }).getAttribute("aria-controls")).toBe(
    listbox.getAttribute("id"),
  );
});

test("the picker falls back to the body outside dialogs", () => {
  render(<Harness initial="Help" />);
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  const listbox = screen.getByRole("listbox", { name: "Transfer destinations" });
  expect(listbox.parentElement).toBe(document.body);
});

test("a mobile tap selection stays closed after a frame so Enter is not swallowed", async () => {
  render(<Harness initial="Help" />);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  box.setSelectionRange(4, 4);
  fireEvent.click(screen.getByRole("button", { name: "Insert transfer mention" }));
  expect(screen.getByRole("listbox", { name: "Transfer destinations" })).toBeInTheDocument();
  // Mobile taps activate via click (no mousedown preventDefault focus dance).
  fireEvent.click(screen.getByRole("option", { name: "@Billing desk" }));
  expect(prompt()).toContain("@participant:p5");
  expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
  // The stale commitSource frame used to re-derive a trigger from old spans
  // here, reopening the picker so the next Enter inserted another mention.
  await act(async () => {
    await new Promise<void>((resolve) => requestAnimationFrame(() => resolve()));
  });
  expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
  const committed = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  committed.focus();
  expect(fireEvent.keyDown(committed, { key: "Enter" })).toBe(true);
  expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
});

test("Tab immediately after editing keeps focus away from the editor", async () => {
  render(<><Harness initial="Help" /><button type="button">Next</button></>);
  const box = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  box.focus();
  fireEvent.change(box, { target: { value: "Helpx" } });
  expect(prompt()).toBe("Helpx");
  const next = screen.getByRole("button", { name: "Next" });
  next.focus();
  // The old commitSource frame called textarea.focus() here, stealing Tab.
  await act(async () => {
    await new Promise<void>((resolve) => requestAnimationFrame(() => resolve()));
  });
  expect(document.activeElement).toBe(next);
});
