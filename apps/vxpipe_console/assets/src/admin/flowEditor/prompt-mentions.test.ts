import { expect, test } from "vitest";
import {
  bindVariableMentions,  byteLength,
  charToByteOffset,
  findParticipantTrigger,
  findVariableTrigger,
  formatVariableReference,
  parseVariableReference,
  rebindAfterEdit,
  repointVariableMentions,
  toByteMentions,
  type Readable,
} from "./prompt-mentions";
import type { PromptMention } from "./types";

const readable: Readable = (section, field) =>
  section === "case" && (field === "status" || field === "external.id");

const neverReadable: Readable = () => false;

test("byte helpers measure UTF-8 offsets", () => {
  expect(byteLength("Transfer to @Billing desk.")).toBe(26);
  expect(byteLength("🙂")).toBe(4);
  // "a" (1 byte) + "🙂" (4 bytes) + "b" (1 byte)
  expect(charToByteOffset("a🙂b", 0)).toBe(0);
  expect(charToByteOffset("a🙂b", 1)).toBe(1);
  expect(charToByteOffset("a🙂b", 3)).toBe(5);
  expect(charToByteOffset("a🙂b", 4)).toBe(6);
});

test("variable references use dot notation for simple names and brackets otherwise", () => {
  expect(formatVariableReference("case", "status")).toBe("{{case.status}}");
  expect(formatVariableReference("case", "external.id")).toBe('{{case["external.id"]}}');
  expect(formatVariableReference("case", "a".repeat(128))).toBe(`{{case.${"a".repeat(128)}}}`);
  expect(formatVariableReference("case", "a".repeat(129))).toBe(`{{case["${"a".repeat(129)}"]}}`);
  expect(parseVariableReference("{{case.status}}")).toEqual({ section: "case", field: "status" });
  expect(parseVariableReference('{{case["external.id"]}}')).toEqual({ section: "case", field: "external.id" });
  expect(parseVariableReference("{{ case.status }}")).toEqual({ section: "case", field: "status" });
  expect(parseVariableReference("{{case.status}")).toBeUndefined();
  expect(parseVariableReference("{{case}}")).toBeUndefined();
  expect(parseVariableReference("{{a.b.c}}")).toBeUndefined();
  expect(parseVariableReference("@Billing desk")).toBeUndefined();
});

test("an @ inside an email address never opens the participant picker", () => {
  const prompt = "Write to support@example.com for help";
  for (const caret of [20, 25, 30]) {
    expect(findParticipantTrigger(prompt, caret)).toBeUndefined();
  }
  expect(findParticipantTrigger("Contact @Billing", 16)).toEqual({ start: 8, query: "Billing" });
  expect(findParticipantTrigger("(@Billing", 9)).toEqual({ start: 1, query: "Billing" });
  expect(findParticipantTrigger("hi @", 4)).toEqual({ start: 3, query: "" });
  expect(findParticipantTrigger("no trigger here", 5)).toBeUndefined();
  // Escaped @ stays literal.
  expect(findParticipantTrigger("mail \\@Billing", 14)).toBeUndefined();
});

test("prose queries keep spaces and periods up to the caret", () => {
  expect(findParticipantTrigger("Contact @billing l", 18)).toEqual({ start: 8, query: "billing l" });
  const dotted = "@" + "a.".repeat(100);
  expect(findParticipantTrigger(dotted, dotted.length)).toEqual({ start: 0, query: dotted.slice(1) });
  expect(findParticipantTrigger("hi @", 4)).toEqual({ start: 3, query: "" });
  expect(findParticipantTrigger("Write to support@example.com for help", 20)).toBeUndefined();
  expect(findParticipantTrigger("@`foo`", 4)).toBeUndefined();
  expect(findParticipantTrigger("@`foo`", 6)).toBeUndefined();
  expect(findParticipantTrigger("@foo", 0)).toBeUndefined();
  expect(findParticipantTrigger("Use `@Billing` literally", 12)).toBeUndefined();
});

test("typing an exact participant name never binds without a selection", () => {
  const before = "Transfer to @";
  const after = "Transfer to @Billing desk.";
  const mentions = rebindAfterEdit(before, after, [], readable);
  expect(mentions).toEqual([]);
});

test("a complete readable variable reference binds automatically when typed", () => {
  const mentions = rebindAfterEdit("Status: {{case.statu}}", "Status: {{case.status}}", [], readable);
  expect(toByteMentions("Status: {{case.status}}", mentions)).toEqual([
    { start: 8, end: 23, text: "{{case.status}}", kind: "variable", section: "case", field: "status" },
  ]);
});

test("incomplete variables stay literal; readable filter stays for whole-prompt scan", () => {
  expect(rebindAfterEdit("", "{{case.", [], readable)).toEqual([]);
  // Whole-prompt readable scan still filters to readable sections.
  const declared: Readable = (section) => section === "case";
  expect(bindVariableMentions("See {{missing.field}}.", declared)).toEqual([]);
});

test("shared markdown parser suppresses leading-space fences", () => {
  const readableAll: Readable = () => true;
  const fenced = "   ```\n{{case.status}}\n   ```\nLive {{case.status}}.";
  expect(bindVariableMentions(fenced, readableAll).map((mention) => mention.text)).toEqual(["{{case.status}}"]);
});

test("typed canonical variables record even when unreadable or unknown", () => {
  const freshUnreadable = rebindAfterEdit("", "{{case.status}}", [], neverReadable);
  expect(freshUnreadable).toHaveLength(1);
  expect(freshUnreadable[0]).toMatchObject({ kind: "variable", section: "case", field: "status" });
  const freshUnknown = rebindAfterEdit("", "See {{missing.field}}.", [], neverReadable);
  expect(freshUnknown).toHaveLength(1);
  expect(freshUnknown[0]).toMatchObject({ section: "missing", field: "field" });
});

test("non-canonical spacing stays literal in edited prose", () => {
  expect(rebindAfterEdit("", "{{ case.status }}", [], readable)).toEqual([]);
});

test("typed participants never bind without selection", () => {
  expect(rebindAfterEdit("Hello. ", "Hello. @Billing desk.", [], readable)).toEqual([]);
});

test("remap and rebind accept explicit edit coordinates", () => {
  const before = "Transfer to @Billing desk.";
  const after = "Please transfer to @Billing desk.";
  const carried: PromptMention[] = [{ start: 12, end: 25, text: "@Billing desk", kind: "participant", participant_ref: "p5" }];
  const beforeBytes = new TextEncoder().encode(before).length;
  const afterBytes = new TextEncoder().encode(after).length;
  const delta = afterBytes - beforeBytes;
  const edit = { beforeStart: 0, beforeEnd: 0, afterStart: 0, afterEnd: delta };
  const remapped = rebindAfterEdit(before, after, carried, readable, edit);
  expect(remapped).toHaveLength(1);
  expect(remapped[0]).toMatchObject({ kind: "participant", participant_ref: "p5" });
});

test("bindings are suppressed in code spans, fenced blocks, link URLs and escapes", () => {
  const readableAll: Readable = () => true;
  expect(bindVariableMentions("Use `{{case.status}}` literally.", readableAll)).toEqual([]);
  const fenced = "## Escalation\n\n```\n{{case.status}}\n```\n";
  expect(bindVariableMentions(fenced, readableAll)).toEqual([]);
  expect(bindVariableMentions("See [docs]({{case.status}}) here.", readableAll)).toEqual([]);
  expect(bindVariableMentions("Escaped \\{{case.status}} stays.", readableAll)).toEqual([]);
  // Outside literals the same reference binds.
  const mixed = "```\n{{case.status}}\n```\nLive {{case.status}} value.";
  expect(bindVariableMentions(mixed, readableAll).map((mention) => mention.text)).toEqual(["{{case.status}}"]);
});

test("pasted prose binds variables but never participants", () => {
  const next = rebindAfterEdit("Hello. ", "Hello. {{case.status}} and @Billing desk.", [], readable);
  expect(next.map((mention) => mention.kind)).toEqual(["variable"]);
});

test("an unrelated edit preserves untouched markdown and literal examples", () => {
  const before = "## Escalation\n\nIf **{{example}}** is disputed, transfer.\n";
  const after = "## Escalation!\n\nIf **{{example}}** is disputed, transfer.\n";
  const mentions = rebindAfterEdit(before, after, [], () => true);
  expect(mentions).toEqual([]);
  expect(after).toBe("## Escalation!\n\nIf **{{example}}** is disputed, transfer.\n");
});

test("surrounding edits shift participant ranges but edits inside drop the binding", () => {
  const prompt = "Transfer to @Billing desk.";
  const carried: PromptMention[] = [{ start: 12, end: 25, text: "@Billing desk", kind: "participant", participant_ref: "p5" }];
  const shifted = rebindAfterEdit(prompt, "Please transfer to @Billing desk.", carried, readable);
  expect(toByteMentions("Please transfer to @Billing desk.", shifted)).toEqual([
    { start: 19, end: 32, text: "@Billing desk", kind: "participant", participant_ref: "p5" },
  ]);
  const editedInside = rebindAfterEdit(prompt, "Transfer to @Billing des.", carried, readable);
  expect(editedInside).toEqual([]);
});

test("emoji before a mention keeps byte ranges exact", () => {
  const after = "🙂 Transfer to @Billing desk.";
  const mentions = rebindAfterEdit("🙂 Transfer to @", after, [], readable);
  expect(mentions).toEqual([]);
});

test("variable trigger opens at the latest unclosed opener", () => {
  const prompt = "Status is {{cas";
  expect(findVariableTrigger(prompt, prompt.length)).toEqual({ start: 10, query: "cas" });
  expect(findVariableTrigger("no trigger", 4)).toBeUndefined();
});

test("renaming a section or field rewrites bound prompts and their ranges", () => {
  const prompt = "If {{case.status}} then {{case.status}}!";
  const mentions = toByteMentions(prompt, bindVariableMentions(prompt, readable));
  expect(mentions).toHaveLength(2);
  const renamed = repointVariableMentions(prompt, mentions, (mention) => mention.kind === "variable", { section: "ticket" });
  expect(renamed.prompt).toBe("If {{ticket.status}} then {{ticket.status}}!");
  expect(renamed.mentions).toEqual([
    { start: 3, end: 20, text: "{{ticket.status}}", kind: "variable", section: "ticket", field: "status" },
    { start: 26, end: 43, text: "{{ticket.status}}", kind: "variable", section: "ticket", field: "status" },
  ]);
  const fieldRenamed = repointVariableMentions(renamed.prompt, renamed.mentions, (mention) => mention.kind === "variable", { field: "external.id" });
  expect(fieldRenamed.prompt).toBe('If {{ticket["external.id"]}} then {{ticket["external.id"]}}!');
  expect(fieldRenamed.mentions[0]).toMatchObject({ section: "ticket", field: "external.id", text: '{{ticket["external.id"]}}' });
  // Participant bindings survive a variable rename untouched.
  const mixed = "Hi @Billing desk, see {{case.status}}.";
  const mixedMentions = toByteMentions(mixed, [
    ...bindVariableMentions(mixed, readable),
    { start: 3, end: 16, text: "@Billing desk", kind: "participant", participant_ref: "p5" },
  ]);
  const kept = repointVariableMentions(mixed, mixedMentions, (mention) => mention.kind === "variable", { section: "ticket" });
  expect(kept.prompt).toBe("Hi @Billing desk, see {{ticket.status}}.");
  expect(kept.mentions.filter((mention) => mention.kind === "participant")).toEqual([
    { start: 3, end: 16, text: "@Billing desk", kind: "participant", participant_ref: "p5" },
  ]);
});
