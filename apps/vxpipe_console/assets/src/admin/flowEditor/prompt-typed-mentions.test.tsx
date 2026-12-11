import { expect, test } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach } from "vitest";
import { useState } from "react";
import { PromptEditor } from "./prompt-editor";
import type { PromptMention } from "./types";
import type { PromptToolOption } from "./prompt-tools";

afterEach(cleanup);

const transfers = [{ ref: "p5", label: "Billing desk" }];
const tools: PromptToolOption[] = [{ ref: "transfer", label: "Transfer", target: { type: "participant_transfer" } }];

function TypedHarness({
  initial = "Help ",
  initialMentions = [] as PromptMention[],
  toolOptions = tools,
}: {
  initial?: string;
  initialMentions?: PromptMention[];
  toolOptions?: PromptToolOption[];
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
        transferOptions={transfers}
        toolOptions={toolOptions}
        variableOptions={[]}
        getDisplayLabel={(mention) => {
          if (mention.kind === "participant") return "@Billing desk";
          if (mention.kind === "tool") return `@${toolOptions.find((t) => t.ref === (mention as { tool_ref: string }).tool_ref)?.label ?? "tool"}`;
          return mention.text;
        }}
      />
      <output data-testid="prompt">{value}</output>
      <output data-testid="mentions">{JSON.stringify(mentions)}</output>
    </>
  );
}

const prompt = () => (screen.getByTestId("prompt") as HTMLElement).textContent!;
const storedMentions = (): PromptMention[] => JSON.parse((screen.getByTestId("mentions") as HTMLElement).textContent!);
const box = () => screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;

test("typing @ shows participants and tools together in one listbox", () => {
  render(<TypedHarness />);
  const field = box();
  field.focus();
  fireEvent.change(field, { target: { value: "Help @" } });
  field.setSelectionRange(6, 6);
  fireEvent.select(field);
  const list = screen.getByRole("listbox");
  expect(list.getAttribute("aria-label")).toMatch(/participants and tools/i);
  expect(screen.getByRole("option", { name: /Billing desk/ })).toBeInTheDocument();
  expect(screen.getByRole("option", { name: /Transfer/ })).toBeInTheDocument();
});

test("selecting a tool writes the typed token with a tool binding", () => {
  render(<TypedHarness />);
  fireEvent.click(screen.getByRole("button", { name: "Insert tool mention" }));
  fireEvent.mouseDown(screen.getByRole("option", { name: /Transfer/ }));
  expect(prompt()).toContain("@tool:transfer");
  expect(storedMentions()).toEqual([
    expect.objectContaining({ kind: "tool", tool_ref: "transfer", text: "@tool:transfer" }),
  ]);
});

test("selecting a participant writes the qualified token", () => {
  render(<TypedHarness />);
  const field = box();
  field.focus();
  fireEvent.change(field, { target: { value: "Talk to @Bill" } });
  field.setSelectionRange(12, 12);
  fireEvent.select(field);
  fireEvent.mouseDown(screen.getByRole("option", { name: /Billing desk/ }));
  expect(prompt()).toContain("@participant:p5");
  expect(storedMentions()).toEqual([
    expect.objectContaining({ kind: "participant", syntax: "qualified", participant_ref: "p5" }),
  ]);
});

test("tool rows render a wrench and expose their kind to assistive tech", () => {
  render(<TypedHarness />);
  fireEvent.click(screen.getByRole("button", { name: "Insert tool mention" }));
  const option = screen.getByRole("option", { name: /Transfer/ });
  const describedBy = option.getAttribute("aria-describedby") ?? "";
  expect(describedBy).toContain("kind-tool");
  expect(document.getElementById(describedBy)?.textContent).toMatch(/tool/i);
  expect(option.querySelector("svg")).not.toBeNull();
});

test("arrow navigation crosses participant and tool rows with one active option", () => {
  render(<TypedHarness />);
  const field = box();
  field.focus();
  fireEvent.change(field, { target: { value: "Help @" } });
  field.setSelectionRange(6, 6);
  fireEvent.select(field);
  const options = screen.getAllByRole("option");
  expect(options.length).toBeGreaterThanOrEqual(2);
  fireEvent.keyDown(field, { key: "ArrowDown" });
  expect(field.getAttribute("aria-activedescendant")).toBe(options[1]!.getAttribute("id"));
  fireEvent.keyDown(field, { key: "Enter" });
  expect(storedMentions()).toHaveLength(1);
});

test("copying a chip selection places authored markdown on the clipboard", () => {
  const mention = { start: 0, end: 14, text: "@tool:transfer", kind: "tool", tool_ref: "transfer", target: { type: "participant_transfer" } } as unknown as PromptMention;
  render(<TypedHarness initial="@tool:transfer ok" initialMentions={[mention]} />);
  const field = box();
  expect(field.value).toContain("@Transfer");
  field.focus();
  field.setSelectionRange(0, 9);
  const store: Record<string, string> = {};
  const event = new Event("copy", { bubbles: true, cancelable: true }) as Event & {
    clipboardData: { setData: (kind: string, value: string) => void; getData: (kind: string) => string };
  };
  event.clipboardData = {
    setData: (kind, value) => { store[kind] = value; },
    getData: (kind) => store[kind] ?? "",
  };
  fireEvent(field, event);
  expect(store["text/plain"]).toContain("@tool:transfer");
});

test("a stale tool mention stays identifiable with a repair action", () => {
  const mention = { start: 4, end: 14, text: "@tool:gone", kind: "tool", tool_ref: "gone", target: { type: "platform", tool: "gone" } } as unknown as PromptMention;
  render(<TypedHarness initial="Use @tool:gone now" initialMentions={[mention]} toolOptions={[]} />);
  expect(screen.getByRole("button", { name: /keep as plain text/i })).toBeInTheDocument();
  expect(document.querySelector('[data-binding="unresolved"]')).not.toBeNull();
});

const mcpTools = [
  { ref: "todo_create", label: "tododist-mcp-server.create_tasks", target: { type: "mcp", integration: "todo-int", tool: "create_tasks" } as const },
  { ref: "other_create", label: "second-server.create_tasks", target: { type: "mcp", integration: "other-int", tool: "create_tasks" } as const },
];

function McpHarness({ options = mcpTools }: { options?: typeof mcpTools }) {
  const [value, setValue] = useState("Help ");
  const [mentions, setMentions] = useState<PromptMention[]>([]);
  return (
    <>
      <PromptEditor
        value={value}
        mentions={mentions}
        readOnly={false}
        onCommit={(prompt, next) => { setValue(prompt); setMentions(next); }}
        transferOptions={[]}
        toolOptions={options}
        variableOptions={[]}
        getDisplayLabel={(mention) => {
          if (mention.kind === "tool") {
            const found = options.find((t) => t.ref === (mention as unknown as { tool_ref: string }).tool_ref);
            return `@${found ? found.label : (mention as unknown as { tool_ref: string }).tool_ref}`;
          }
          return mention.text;
        }}
      />
      <output data-testid="prompt">{value}</output>
      <output data-testid="mentions">{JSON.stringify(mentions)}</output>
    </>
  );
}

const mcpPrompt = () => (screen.getByTestId("prompt") as HTMLElement).textContent!;
const mcpMentions = (): PromptMention[] => JSON.parse((screen.getByTestId("mentions") as HTMLElement).textContent!);
const mcpBox = () => screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;

function typeQuery(query: string) {
  const field = mcpBox();
  field.focus();
  fireEvent.change(field, { target: { value: `Help ${query}` } });
  field.setSelectionRange(`Help ${query}`.length, `Help ${query}`.length);
  fireEvent.select(field);
}

test("connection, remote-name and dotted queries all find the intended MCP tool", () => {
  render(<McpHarness />);
  for (const query of ["@tododist-mcp-server", "@create_tasks", "@tododist-mcp-server.create_tasks"]) {
    typeQuery(query);
    expect(screen.getByRole("listbox", { name: "Participants and tools" })).toBeInTheDocument();
    expect(screen.getByRole("option", { name: "@tododist-mcp-server.create_tasks" })).toBeInTheDocument();
    fireEvent.keyDown(mcpBox(), { key: "Escape" });
    expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
  }
  // The tool-name-only query shows both qualified rows.
  typeQuery("@create_tasks");
  expect(screen.getByRole("option", { name: "@tododist-mcp-server.create_tasks" })).toBeInTheDocument();
  expect(screen.getByRole("option", { name: "@second-server.create_tasks" })).toBeInTheDocument();
});

test("selecting an MCP tool stores the alias plus integration identity and renders the dotted badge", () => {
  render(<McpHarness />);
  typeQuery("@tododist-mcp-server.create_tasks");
  fireEvent.mouseDown(screen.getByRole("option", { name: "@tododist-mcp-server.create_tasks" }));
  expect(mcpPrompt()).toContain("@tool:todo_create");
  expect(mcpMentions()).toEqual([
    expect.objectContaining({
      kind: "tool",
      tool_ref: "todo_create",
      text: "@tool:todo_create",
      target: { type: "mcp", integration: "todo-int", tool: "create_tasks" },
    }),
  ]);
  // The selected badge shows the dotted label beside a wrench, including the
  // visible textarea value that survives save and reopen.
  expect(mcpBox().value).toContain("@tododist-mcp-server.create_tasks");
  const chip = document.querySelector('.prompt-binding[data-binding="tool"]');
  expect(chip).not.toBeNull();
  expect(chip!.querySelector("svg")).not.toBeNull();
  expect(chip!.textContent).toContain("tododist-mcp-server.create_tasks");
});

test("dismissing even the exact typed match keeps literal text with no binding", () => {
  render(<McpHarness />);
  typeQuery("@tododist-mcp-server.create_tasks");
  expect(screen.getByRole("option", { name: "@tododist-mcp-server.create_tasks" })).toBeInTheDocument();
  fireEvent.keyDown(mcpBox(), { key: "Escape" });
  expect(mcpPrompt()).toBe("Help @tododist-mcp-server.create_tasks");
  expect(mcpMentions()).toEqual([]);
});

test("renaming the connection updates the badge while the binding keeps its identity", () => {
  const renamed = [
    { ref: "todo_create", label: "renamed-server.create_tasks", target: { type: "mcp", integration: "todo-int", tool: "create_tasks" } as const },
  ];
  const { rerender } = render(<McpHarness />);
  typeQuery("@tododist-mcp-server.create_tasks");
  fireEvent.mouseDown(screen.getByRole("option", { name: "@tododist-mcp-server.create_tasks" }));
  expect(mcpMentions()).toHaveLength(1);
  rerender(<McpHarness options={renamed} />);
  // Display follows the new connection label; identity still names todo-int.
  expect(mcpBox().value).toContain("@renamed-server.create_tasks");
  expect(mcpMentions()).toEqual([
    expect.objectContaining({ target: { type: "mcp", integration: "todo-int", tool: "create_tasks" } }),
  ]);
});

test("IME composition keeps the combined mention picker available on commit", () => {
  render(<McpHarness />);
  const field = mcpBox();
  field.focus();
  fireEvent.compositionStart(field);
  fireEvent.change(field, { target: { value: "Help @tododist" } });
  field.setSelectionRange("Help @tododist".length, "Help @tododist".length);
  fireEvent.compositionEnd(field, { target: { value: "Help @tododist" } });
  expect(screen.getByRole("listbox", { name: "Participants and tools" })).toBeInTheDocument();
  expect(screen.getByRole("option", { name: "@tododist-mcp-server.create_tasks" })).toBeInTheDocument();
});
test("cutting a chip selection removes the binding and copies authored markdown", () => {
  const mention = { start: 0, end: 14, text: "@tool:transfer", kind: "tool", tool_ref: "transfer", target: { type: "participant_transfer" } } as unknown as PromptMention;
  render(<TypedHarness initial="@tool:transfer ok" initialMentions={[mention]} />);
  const field = box();
  expect(field.value).toContain("@Transfer");
  field.focus();
  field.setSelectionRange(0, 9);
  const store: Record<string, string> = {};
  const event = new Event("cut", { bubbles: true, cancelable: true }) as Event & {
    clipboardData: { setData: (kind: string, value: string) => void; getData: (kind: string) => string };
  };
  event.clipboardData = {
    setData: (kind, value) => { store[kind] = value; },
    getData: (kind) => store[kind] ?? "",
  };
  fireEvent(field, event);
  expect(store["text/plain"]).toContain("@tool:transfer");
  expect(prompt()).toBe(" ok");
  expect(storedMentions()).toEqual([]);
});

test("the prompt panel feeds catalog dotted tool labels into the combined picker", async () => {
  const { AgentPromptPanel } = await import("./agent-prompt-panel");
  const { useState } = await import("react");
  function PanelHarness() {
    const [document, setDocument] = useState({
      readOnly: false,
      source: {
        schema_version: "20261128.01",
        defaults: { model_type: "llm", capabilities: {
          model_inference: { provider: "fixture", model: "test" },
          text_to_speech: { provider: "morse", model: "morse" },
          speech_to_text: { provider: "morse", model: "morse" },
        } },
        participants: {
          p1: {
            type: "agent",
            prompt: "Help.",
            transfers: ["p2"],
            tools: { lookup: { type: "mcp", integration: "billing", tool: "get_invoice" } },
          },
          p2: { type: "agent", name: "Billing desk", prompt: "Billing help." },
        },
      },
    });
    return (
      <AgentPromptPanel
        document={document as never}
        onChange={(next) => setDocument(next as never)}
        participantKey="p1"
        catalog={{ tools: [], mcpAvailable: true, integrationLabels: { billing: "billing-conn" } }}
      />
    );
  }
  render(<PanelHarness />);
  const field = screen.getByRole("textbox", { name: "Prompt" }) as HTMLTextAreaElement;
  field.focus();
  fireEvent.change(field, { target: { value: "Help @bill" } });
  field.setSelectionRange("Help @bill".length, "Help @bill".length);
  fireEvent.select(field);
  // Participant and MCP tool share one listbox; the tool row shows the
  // connection display name, a literal dot and the remote tool name.
  expect(screen.getByRole("listbox", { name: "Participants and tools" })).toBeInTheDocument();
  expect(screen.getByRole("option", { name: "@Billing desk" })).toBeInTheDocument();
  expect(screen.getByRole("option", { name: "@billing-conn.get_invoice" })).toBeInTheDocument();
});

test("reopening a reused alias labels the saved target and follows connection renames", async () => {
  const { AgentPromptPanel } = await import("./agent-prompt-panel");
  const document = {readOnly: false, source: {participants: {agent: {
    type: "agent", prompt: "@tool:tasks",
    tools: {tasks: {type: "mcp", integration: "home", tool: "remove_task"}},
    prompt_mentions: [{kind: "tool", text: "@tool:tasks", start: 0, end: 11,
      tool_ref: "tasks", target: {type: "mcp", integration: "work", tool: "create_tasks"}}],
  }}}} as const;
  const panel = (work: string) => <AgentPromptPanel document={document as never} onChange={() => {}} participantKey="agent"
    catalog={{tools: [], mcpAvailable: true, integrationLabels: {work, home: "Home"}}} />;
  const {rerender} = render(panel("Work"));
  expect(screen.getByRole("textbox", {name: "Prompt"})).toHaveValue("@Work.create_tasks");
  expect(screen.getByRole("button", {name: /Update to Home.remove_task/i})).toBeInTheDocument();
  rerender(panel("tododist-mcp-server"));
  expect(screen.getByRole("textbox", {name: "Prompt"})).toHaveValue("@tododist-mcp-server.create_tasks");
});
