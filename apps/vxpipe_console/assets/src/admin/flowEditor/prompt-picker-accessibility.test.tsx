import { expect, test } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach } from "vitest";
import { useState } from "react";
import { PromptEditor } from "./prompt-editor";
import type { PromptMention, ToolMentionTarget } from "./types";
import { sameToolTarget } from "./prompt-tools";

afterEach(cleanup);

function Harness({
  initial = "Help ",
  initialMentions = [] as PromptMention[],
  toolOptions = [] as { ref: string; label: string; target: ToolMentionTarget }[],
  transferOptions = [] as { ref: string; label: string }[],
}: {
  initial?: string;
  initialMentions?: PromptMention[];
  toolOptions?: { ref: string; label: string; target: ToolMentionTarget }[];
  transferOptions?: { ref: string; label: string }[];
}) {
  const [value, setValue] = useState(initial);
  const [mentions, setMentions] = useState<PromptMention[]>(initialMentions);
  return (
    <>
      <PromptEditor
        value={value}
        mentions={mentions}
        readOnly={false}
        onCommit={(prompt, next) => { setValue(prompt); setMentions(next); }}
        transferOptions={transferOptions}
        toolOptions={toolOptions}
        variableOptions={[]}
        getDisplayLabel={(mention) => {
          if (mention.kind === "participant") return "@Billing desk";
          if (mention.kind === "tool") {
            const found = toolOptions.find((t) => t.ref === (mention as { tool_ref: string }).tool_ref);
            return `@${found ? found.label : (mention as { tool_ref: string }).tool_ref}`;
          }
          return mention.text;
        }}
      />
      <output data-testid="prompt">{value}</output>
      <output data-testid="mentions">{JSON.stringify(mentions)}</output>
    </>
  );
}

const prompt = () => (screen.getByTestId("prompt") as HTMLElement).textContent!;
const stored = (): PromptMention[] => JSON.parse((screen.getByTestId("mentions") as HTMLElement).textContent!);
const box = () => screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;

function typeQuery(q: string) {
  const field = box();
  field.focus();
  fireEvent.change(field, { target: { value: `Help ${q}` } });
  field.setSelectionRange(`Help ${q}`.length, `Help ${q}`.length);
  fireEvent.select(field);
}

test("rows show icon plus name without a visible @ while keeping @ in the accessible name", () => {
  render(<Harness transferOptions={[{ ref: "p5", label: "Billing desk" }]} toolOptions={[{ ref: "transfer", label: "transfer", target: { type: "participant_transfer" } }]} />);
  const field = box();
  field.focus();
  fireEvent.change(field, { target: { value: "Help @" } });
  field.setSelectionRange(6, 6);
  fireEvent.select(field);
  const option = screen.getByRole("option", { name: "@Billing desk" });
  // Visible row must not render an @ glyph; the accessible name preserves it.
  expect(option.textContent).not.toMatch(/^@/);
  expect(option.textContent).toContain("Billing desk");
  expect(option.getAttribute("aria-label")).toContain("@Billing desk");
});

test("duplicate dotted labels expose the local alias in the menu only", () => {
  const dup = [
    { ref: "todo_create", label: "conn.create_tasks", target: { type: "mcp", integration: "todo-int", tool: "create_tasks" } as ToolMentionTarget },
    { ref: "other_create", label: "conn.create_tasks", target: { type: "mcp", integration: "other-int", tool: "create_tasks" } as ToolMentionTarget },
  ];
  render(<Harness toolOptions={dup} />);
  typeQuery("@conn.create_tasks");
  const options = screen.getAllByRole("option");
  expect(options).toHaveLength(2);
  // Accessible names distinguish the two rows by alias.
  const names = options.map((o) => o.getAttribute("aria-label") ?? o.textContent ?? "");
  expect(names[0]).not.toBe(names[1]);
  expect(names.join(" ")).toContain("todo_create");
  expect(names.join(" ")).toContain("other_create");
});

test("selected tool equality ignores property order", () => {
  const a = { type: "mcp", integration: "todo-int", tool: "create_tasks" } as ToolMentionTarget;
  const b = { tool: "create_tasks", type: "mcp", integration: "todo-int" } as unknown as ToolMentionTarget;
  expect(sameToolTarget(a, b)).toBe(true);
});

test("literal escape never opens the picker", () => {
  render(<Harness transferOptions={[{ ref: "p5", label: "Billing desk" }]} />);
  const field = box();
  field.focus();
  fireEvent.change(field, { target: { value: "Help \\@Billing" } });
  field.setSelectionRange("Help \\@Billing".length, "Help \\@Billing".length);
  fireEvent.select(field);
  expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
});

test("deletion back to bare @ keeps the picker open", () => {
  render(<Harness transferOptions={[{ ref: "p5", label: "Billing desk" }]} />);
  const field = box();
  field.focus();
  fireEvent.change(field, { target: { value: "Help @Billing" } });
  field.setSelectionRange("Help @Billing".length, "Help @Billing".length);
  fireEvent.select(field);
  expect(screen.getByRole("listbox")).toBeInTheDocument();
  fireEvent.change(field, { target: { value: "Help @" } });
  field.setSelectionRange(6, 6);
  fireEvent.select(field);
  expect(screen.getByRole("listbox")).toBeInTheDocument();
  expect(screen.getByRole("option", { name: "@Billing desk" })).toBeInTheDocument();
});

test("retargeting the same alias marks the chip stale with a selection repair", () => {
  const staleMention = {
    start: 4, end: 21, text: "@tool:todo_create", kind: "tool",
    tool_ref: "todo_create", target: { type: "mcp", integration: "old-int", tool: "old_tool" },
  } as unknown as PromptMention;
  const current = [
    { ref: "todo_create", label: "conn.create_tasks", target: { type: "mcp", integration: "new-int", tool: "create_tasks" } as ToolMentionTarget },
  ];
  render(<Harness initial="Use @tool:todo_create now" initialMentions={[staleMention]} toolOptions={current} />);
  expect(document.querySelector('[data-binding="unresolved"]')).not.toBeNull();
  expect(screen.getByRole("button", { name: /keep as plain text/i })).toBeInTheDocument();
  // A reused alias must offer a selection repair, not only unbinding.
  expect(screen.getByRole("button", { name: /update/i })).toBeInTheDocument();
});

test("focused bound tool exposes kind and label to assistive tech", () => {
  const mention = {
    start: 4, end: 21, text: "@tool:todo_create", kind: "tool",
    tool_ref: "todo_create", target: { type: "mcp", integration: "todo-int", tool: "create_tasks" },
  } as unknown as PromptMention;
  const current = [
    { ref: "todo_create", label: "conn.create_tasks", target: { type: "mcp", integration: "todo-int", tool: "create_tasks" } as ToolMentionTarget },
  ];
  render(<Harness initial="Use @tool:todo_create now" initialMentions={[mention]} toolOptions={current} />);
  const field = box();
  field.focus();
  // Caret inside the bound chip.
  field.setSelectionRange(6, 6);
  fireEvent.select(field);
  const describedBy = field.getAttribute("aria-describedby") ?? "";
  expect(describedBy.length).toBeGreaterThan(0);
  const description = describedBy.split(" ").map((id) => document.getElementById(id)?.textContent ?? "").join(" ");
  expect(description).toMatch(/tool/i);
  expect(description).toContain("conn.create_tasks");
});

test("Escape closes the exact-match popup on first press and keyup select does not reopen", () => {
  const tools = [
    { ref: "todo_create", label: "tododist-mcp-server.create_tasks", target: { type: "mcp", integration: "todo-int", tool: "create_tasks" } as ToolMentionTarget },
  ];
  render(<Harness toolOptions={tools} />);
  typeQuery("@tododist-mcp-server.create_tasks");
  expect(screen.getByRole("listbox")).toBeInTheDocument();
  const field = box();
  fireEvent.keyDown(field, { key: "Escape" });
  expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
  // React can synthesize a selection change from the Escape keyup; it must not reopen.
  fireEvent.select(field);
  expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
  expect(prompt()).toBe("Help @tododist-mcp-server.create_tasks");
  expect(stored()).toEqual([]);
});

test("Tab closes the picker without trapping focus", () => {
  render(<Harness transferOptions={[{ ref: "p5", label: "Billing desk" }]} />);
  const field = box();
  field.focus();
  fireEvent.change(field, { target: { value: "Help @" } });
  field.setSelectionRange(6, 6);
  fireEvent.select(field);
  expect(screen.getByRole("listbox")).toBeInTheDocument();
  fireEvent.keyDown(field, { key: "Tab" });
  expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
});

test("IME Escape during composition does not dismiss the picker", () => {
  render(<Harness transferOptions={[{ ref: "p5", label: "Billing desk" }]} />);
  const field = box();
  field.focus();
  fireEvent.compositionStart(field);
  fireEvent.change(field, { target: { value: "Help @Bill" } });
  field.setSelectionRange("Help @Bill".length, "Help @Bill".length);
  fireEvent.select(field);
  // Picker is suppressed during composition; ending composition shows it.
  // An IME Escape (isComposing) must not be swallowed as a picker dismiss.
  const escapeDuringComposition = fireEvent.keyDown(field, { key: "Escape", isComposing: true } as unknown as KeyboardEventInit);
  // If the component swallowed IME Escape it would preventDefault; it must not.
  expect(escapeDuringComposition).toBe(true);
  fireEvent.compositionEnd(field);
  expect(screen.getByRole("listbox")).toBeInTheDocument();
});

test("ArrowDown reveals the active option while keeping textarea focus", () => {
  const many = Array.from({ length: 30 }, (_, i) => ({
    ref: `tool_${i}`,
    label: `conn.tool_${i}`,
    target: { type: "host", tool: `tool_${i}` } as ToolMentionTarget,
  }));
  render(<Harness toolOptions={many} />);
  const field = box();
  field.focus();
  fireEvent.change(field, { target: { value: "Help @" } });
  field.setSelectionRange(6, 6);
  fireEvent.select(field);
  const scrollSpy: string[] = [];
  const options = screen.getAllByRole("option");
  for (const o of options) {
    const el = o as HTMLElement;
    el.scrollIntoView = () => {
      scrollSpy.push(o.getAttribute("id") ?? "");
    };
  }
  fireEvent.keyDown(field, { key: "ArrowDown" });
  expect(document.activeElement).toBe(field);
  expect(scrollSpy.length).toBeGreaterThan(0);
  expect(scrollSpy).toContain(field.getAttribute("aria-activedescendant"));
});
