import { expect, test } from "vitest";
import {
  applyTextareaEdit,
  isInsideSpan,
  normalizeSpansForTextarea,
  normalizeTextareaText,
  projectPrompt,
  applyProjectedEdit,
  insertMentionAtProjectedSelection,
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
