import type { PromptMention } from "./types";
import { expect, test } from "vitest";
import {
  applyTextareaEdit,
  isInsideSpan,
  mentionsEqual,
  normalizeSpansForTextarea,
  normalizeTextareaText,
  projectPrompt,
  applyProjectedEdit,
  insertMentionAtProjectedSelection,
  selectedAuthoredText,
} from "./prompt-editor-transactions";

const readable = (section: string, field: string) => section === "case" && field === "status";

test("projected text uses visible labels but preserves source offsets", () => {
  const source = "Transfer to @Old.";
  const mentions = [{ start: 12, end: 16, text: "@Old", kind: "participant", participant_ref: "p5" } as const];
  const model = projectPrompt(source, [...mentions], () => "@Billing desk");
  expect(model.projected).toBe("Transfer to @Billing desk.");
  expect(model.spans).toHaveLength(1);
  expect(model.spans[0]).toMatchObject({ sourceCharStart: 12, sourceCharEnd: 16, display: "@Billing desk" });
});

test("typing at the mapped caret keeps untouched spans byte-identical", () => {
  const source = "Hi @Old ok";
  const mentions = [{ start: 3, end: 7, text: "@Old", kind: "participant", participant_ref: "p5" } as const];
  const before = projectPrompt(source, [...mentions], () => "@Billing desk");
  // Caret at end of projected "Hi @Billing desk ok" (20 chars), type "!".
  const after = `${before.projected}!`;
  const result = applyProjectedEdit({
    sourceBefore: source,
    mentionsBefore: [...mentions],
    spansBefore: before.spans,
    projectedBefore: before.projected,
    preStart: before.projected.length,
    preEnd: before.projected.length,
    inputType: "insertText",
    projectedAfter: after,
    isReadable: readable,
  });
  expect(result.prompt).toBe("Hi @Old ok!");
  expect(result.mentions).toEqual([...mentions]);
});

test("duplicate equal variable spans map by position, not text search", () => {
  const source = "{{case.status}} then {{case.status}}!";
  const mentions = [
    { start: 0, end: 15, text: "{{case.status}}", kind: "variable", section: "case", field: "status" },
    { start: 21, end: 36, text: "{{case.status}}", kind: "variable", section: "case", field: "status" },
  ] as const;
  const before = projectPrompt(source, [...mentions], (m) => m.text);
  expect(before.projected).toBe(source);
  // Delete the "!" at the very end (forward/backward direction anchored at caret).
  const after = "{{case.status}} then {{case.status}}";
  const result = applyProjectedEdit({
    sourceBefore: source,
    mentionsBefore: [...mentions],
    spansBefore: before.spans,
    projectedBefore: before.projected,
    preStart: after.length,
    preEnd: after.length + 1,
    inputType: "deleteContentForward",
    projectedAfter: after,
    isReadable: readable,
  });
  expect(result.prompt).toBe(after);
  expect(result.mentions).toHaveLength(2);
  expect(result.mentions[0]).toMatchObject({ start: 0, end: 15 });
  expect(result.mentions[1]).toMatchObject({ start: 21, end: 36 });
});

test("toolbar insertion at a selection never deletes the next character", () => {
  const source = "Help";
  const before = projectPrompt(source, [], undefined);
  const result = insertMentionAtProjectedSelection({
    sourceBefore: source,
    mentionsBefore: [],
    spansBefore: before.spans,
    selStart: 2,
    selEnd: 2,
    authored: "@Billing desk",
    mention: { kind: "participant", participant_ref: "p5", text: "@Billing desk" },
    trailingSpace: true,
  });
  expect(result.prompt).toBe("He @Billing desk lp");
  expect(result.mentions[0]).toMatchObject({ start: 3, end: 16, participant_ref: "p5" });
});

test("typing AB at the end after a longer rename keeps the caret after the mention", () => {
  const source = "Hi @Old";
  const mentions = [{ start: 3, end: 7, text: "@Old", kind: "participant", participant_ref: "p5" } as const];
  const getDisplayLabel = () => "@Billing desk";
  const before = projectPrompt(source, [...mentions], getDisplayLabel);
  const normalizedBefore = normalizeTextareaText(before.projected);
  expect(normalizedBefore).toBe("Hi @Billing desk");
  const preEnd = normalizedBefore.length;
  const afterA = `${normalizedBefore}A`;
  const edit = applyTextareaEdit as (options: Record<string, unknown>) => {
    prompt: string;
    mentions: typeof mentions;
    sourceCaret: number;
    normalizedCaret: number;
  };
  const first = edit({
    sourceBefore: source,
    mentionsBefore: [...mentions],
    spansBefore: before.spans,
    projectedBefore: before.projected,
    normalizedBefore,
    preStartNorm: preEnd,
    preEndNorm: preEnd,
    inputType: "insertText",
    normalizedAfter: afterA,
    isReadable: readable,
    getDisplayLabel,
  });
  expect(first.prompt).toBe("Hi @OldA");
  expect(first.normalizedCaret).toBe(afterA.length);
  const rebuilt = projectPrompt(first.prompt, [...first.mentions], getDisplayLabel);
  const rebuiltNormalized = normalizeTextareaText(rebuilt.projected);
  expect(rebuiltNormalized).toBe("Hi @Billing deskA");
  expect(isInsideSpan(normalizeSpansForTextarea(rebuilt.spans, rebuilt.projected), first.normalizedCaret)).toBe(false);
  const afterB = `${rebuiltNormalized.slice(0, first.normalizedCaret)}B${rebuiltNormalized.slice(first.normalizedCaret)}`;
  const second = edit({
    sourceBefore: first.prompt,
    mentionsBefore: [...first.mentions],
    spansBefore: rebuilt.spans,
    projectedBefore: rebuilt.projected,
    normalizedBefore: rebuiltNormalized,
    preStartNorm: first.normalizedCaret,
    preEndNorm: first.normalizedCaret,
    inputType: "insertText",
    normalizedAfter: afterB,
    isReadable: readable,
    getDisplayLabel,
  });
  expect(second.prompt).toBe("Hi @OldAB");
  expect(second.normalizedCaret).toBe(afterB.length);
});

test("tool insertion stores the typed token with alias plus target identity", () => {
  const source = "Use  now";
  const before = projectPrompt(source, [], undefined);
  const result = insertMentionAtProjectedSelection({
    sourceBefore: source,
    mentionsBefore: [],
    spansBefore: before.spans,
    selStart: 4,
    selEnd: 4,
    authored: "@tool:transfer",
    mention: { kind: "tool", tool_ref: "transfer", target: { type: "participant_transfer" }, text: "@tool:transfer" },
    trailingSpace: true,
  });
  expect(result.prompt).toBe("Use @tool:transfer now");
  expect(result.mentions).toEqual([
    expect.objectContaining({ kind: "tool", tool_ref: "transfer", text: "@tool:transfer", start: 4, end: 18 }),
  ]);
  const rebuilt = projectPrompt(result.prompt, result.mentions, () => "@Transfer");
  expect(rebuilt.projected).toBe("Use @Transfer now");
});

test("qualified participant insertion stores syntax alongside the ref", () => {
  const before = projectPrompt("Hi ", [], undefined);
  const result = insertMentionAtProjectedSelection({
    sourceBefore: "Hi ",
    mentionsBefore: [],
    spansBefore: before.spans,
    selStart: 3,
    selEnd: 3,
    authored: "@participant:p5",
    mention: { kind: "participant", participant_ref: "p5", syntax: "qualified", text: "@participant:p5" },
    trailingSpace: true,
  });
  expect(result.mentions).toEqual([
    expect.objectContaining({ kind: "participant", syntax: "qualified", participant_ref: "p5", text: "@participant:p5" }),
  ]);
  expect(mentionsEqual(result.mentions, [{ ...result.mentions[0]!, syntax: undefined } as unknown as PromptMention])).toBe(false);
});

test("tool mentions survive unrelated edits with identity restored", () => {
  const mention = {
    start: 4, end: 18, text: "@tool:transfer", kind: "tool", tool_ref: "transfer",
    target: { type: "participant_transfer" },
  } as unknown as PromptMention;
  const source = "Use @tool:transfer!";
  const before = projectPrompt(source, [mention], () => "@Transfer");
  // Type "?" at the end: the tool binding shifts but keeps alias + target.
  const after = `${before.projected}?`;
  const result = applyProjectedEdit({
    sourceBefore: source,
    mentionsBefore: [mention],
    spansBefore: before.spans,
    projectedBefore: before.projected,
    preStart: before.projected.length,
    preEnd: before.projected.length,
    inputType: "insertText",
    projectedAfter: after,
    isReadable: readable,
  });
  expect(result.prompt).toBe("Use @tool:transfer!?");
  expect(result.mentions).toEqual([
    expect.objectContaining({ kind: "tool", tool_ref: "transfer", target: { type: "participant_transfer" } }),
  ]);
});

test("clipboard text emits full authored tokens for partial chip selections", () => {
  const participant = { start: 0, end: 15, text: "@participant:p5", kind: "participant", participant_ref: "p5" } as PromptMention;
  const tool = { start: 16, end: 30, text: "@tool:transfer", kind: "tool", tool_ref: "transfer", target: { type: "participant_transfer" } } as unknown as PromptMention;
  const source = "@participant:p5 @tool:transfer";
  const model = projectPrompt(source, [participant, tool], (mention) =>
    mention.kind === "participant" ? "@Billing desk" : mention.kind === "tool" ? "@Transfer" : mention.text);
  expect(model.projected).toBe("@Billing desk @Transfer");
  const spans = normalizeSpansForTextarea(model.spans, model.projected);
  // Partial edge selections still copy the full authored tokens.
  expect(selectedAuthoredText(model.projected, spans, 3, 14)).toBe("@participant:p5 ");
  expect(selectedAuthoredText(model.projected, spans, 0, 5)).toBe("@participant:p5");
  expect(selectedAuthoredText(model.projected, spans, 13, 15)).toBe(" @tool:transfer");
  expect(selectedAuthoredText(model.projected, spans, 5, 5)).toBe("");
});
