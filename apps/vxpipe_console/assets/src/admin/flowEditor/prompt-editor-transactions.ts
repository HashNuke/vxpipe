import { sameToolTarget } from "./prompt-tools";
import type { PromptMention, ToolMentionTarget } from "./types";
import {
  byteLength,
  charToByteOffset,
  createPromptByteIndex,
  isEscaped,
  rebindAfterEdit,
  remapMentions,
  type EditCoordinates,
  type Readable,
} from "./prompt-mentions";

export type ProjectedSpan = {
  mention: PromptMention;
  sourceByteStart: number;
  sourceByteEnd: number;
  sourceCharStart: number;
  sourceCharEnd: number;
  projectedStart: number;
  projectedEnd: number;
  display: string;
};

export type ProjectedModel = {
  projected: string;
  spans: ProjectedSpan[];
};

/**
 * Browser textareas normalize CRLF and CR to LF in the DOM value.
 * Keep the authored source byte-identical and project a normalized
 * snapshot for the textarea, mapping caret/selection offsets at the
 * CRLF boundary so unrelated edits preserve the original pair.
 */
export function normalizeTextareaText(projected: string): string {
  return projected.replace(/\r\n/g, "\n").replace(/\r/g, "\n");
}

/** Denormalized projected offset -> normalized textarea offset. */
export function projectedToNormalizedOffset(projected: string, offset: number): number {
  const clamped = Math.max(0, Math.min(offset, projected.length));
  let normalized = 0;
  let index = 0;
  while (index < clamped) {
    if (projected[index] === "\r" && projected[index + 1] === "\n") {
      if (index + 2 <= clamped) {
        index += 2;
        normalized += 1;
      } else {
        // Caret between \r and \n has no textarea position; keep it before the newline.
        return normalized;
      }
    } else {
      index += 1;
      normalized += 1;
    }
  }
  return normalized;
}

/** Normalized textarea offset -> denormalized projected offset. */
export function normalizedToProjectedOffset(projected: string, offset: number): number {
  const normalizedLength = normalizeTextareaText(projected).length;
  const clamped = Math.max(0, Math.min(offset, normalizedLength));
  let p = 0;
  let n = 0;
  while (n < clamped && p < projected.length) {
    if (projected[p] === "\r" && projected[p + 1] === "\n") {
      p += 2;
      n += 1;
    } else {
      p += 1;
      n += 1;
    }
  }
  return p;
}

/** Rebase bound spans to normalized textarea coordinates (mentions never contain newlines). */
export function normalizeSpansForTextarea(
  spans: readonly ProjectedSpan[],
  projected: string,
): ProjectedSpan[] {
  return spans.map((span) => ({
    ...span,
    projectedStart: projectedToNormalizedOffset(projected, span.projectedStart),
    projectedEnd: projectedToNormalizedOffset(projected, span.projectedEnd),
  }));
}

/**
 * Projects stored source + metadata to visible label coordinates.
 * Single byte-index pass: no per-mention full-prompt re-encode.
 */
export function projectPrompt(
  source: string,
  mentions: readonly PromptMention[],
  getDisplayLabel?: (mention: PromptMention) => string,
): ProjectedModel {
  const sorted = [...mentions].sort((a, b) => a.start - b.start || a.end - b.end);
  if (!sorted.length) return { projected: source, spans: [] };
  const index = createPromptByteIndex(source);
  const total = index.total;
  let projected = "";
  let cursorChar = 0;
  const spans: ProjectedSpan[] = [];
  for (const mention of sorted) {
    if (mention.start < 0 || mention.end > total || mention.end <= mention.start) continue;
    const startChar = index.byteToChar.get(mention.start);
    const endChar = index.byteToChar.get(mention.end);
    if (startChar === undefined || endChar === undefined || endChar <= startChar) continue;
    if (startChar < cursorChar) continue;
    if (source.slice(startChar, endChar) !== mention.text) continue;
    projected += source.slice(cursorChar, startChar);
    const display = getDisplayLabel ? getDisplayLabel(mention) : mention.text;
    const spanStart = projected.length;
    projected += display;
    spans.push({
      mention,
      sourceByteStart: mention.start,
      sourceByteEnd: mention.end,
      sourceCharStart: startChar,
      sourceCharEnd: endChar,
      projectedStart: spanStart,
      projectedEnd: spanStart + display.length,
      display,
    });
    cursorChar = endChar;
  }
  projected += source.slice(cursorChar);
  return { projected, spans };
}

export type DerivedEdit = { delStart: number; delEnd: number; inserted: string };

/**
 * Derives the edited projected range from the pre-edit selection and the
 * actual after value. Anchored at the pre-edit selection so duplicate equal
 * spans elsewhere never confuse the mapping.
 */
export function deriveProjectedEdit(
  before: string,
  after: string,
  preStart: number,
  preEnd: number,
  inputType: string,
): DerivedEdit {
  const a = Math.max(0, Math.min(preStart, before.length));
  const b = Math.max(0, Math.min(preEnd, before.length));
  const start = Math.min(a, b);
  const end = Math.max(a, b);
  const delta = after.length - before.length;
  if (inputType.startsWith("delete")) {
    if (end > start) return { delStart: start, delEnd: end, inserted: "" };
    const removed = before.length - after.length;
    if (removed <= 0) return { delStart: start, delEnd: start, inserted: "" };
    const backward =
      inputType.includes("Backward") ||
      inputType.includes("backward") ||
      inputType === "deleteContentBackward" ||
      (!inputType.includes("Forward") && !inputType.includes("forward"));
    if (backward) {
      return { delStart: Math.max(0, start - removed), delEnd: start, inserted: "" };
    }
    return { delStart: start, delEnd: Math.min(before.length, start + removed), inserted: "" };
  }
  if (end > start) {
    const insertedLength = delta + (end - start);
    return { delStart: start, delEnd: end, inserted: insertedLength > 0 ? after.slice(start, start + insertedLength) : "" };
  }
  return { delStart: start, delEnd: start, inserted: delta > 0 ? after.slice(start, start + delta) : "" };
}

function spanAt(spans: readonly ProjectedSpan[], offset: number): ProjectedSpan | undefined {
  let lo = 0;
  let hi = spans.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const span = spans[mid]!;
    if (offset < span.projectedStart) hi = mid - 1;
    else if (offset >= span.projectedEnd) lo = mid + 1;
    else return span;
  }
  return undefined;
}

/** Prefix sums of (sourceLen - projectedLen) for binary-search offset mapping. */
function prefixDeltas(spans: readonly ProjectedSpan[]): number[] {
  const prefix = new Array<number>(spans.length + 1);
  prefix[0] = 0;
  for (let i = 0; i < spans.length; i++) {
    const span = spans[i]!;
    prefix[i + 1] = prefix[i]! + (span.sourceCharEnd - span.sourceCharStart - (span.projectedEnd - span.projectedStart));
  }
  return prefix;
}

function deltaBefore(spans: readonly ProjectedSpan[], prefix: number[], offset: number): number {
  let lo = 0;
  let hi = spans.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (spans[mid]!.projectedEnd <= offset) lo = mid + 1;
    else hi = mid;
  }
  return prefix[lo]!;
}

/**
 * Maps a projected range to source chars in one linear prefix pass plus
 * binary searches. Overlapping spans expand to full source ranges so a
 * partial deletion drops the whole binding.
 */
export function mapProjectedRangeToSource(
  spans: readonly ProjectedSpan[],
  delStart: number,
  delEnd: number,
): { sourceStart: number; sourceEnd: number; overlapped: ProjectedSpan[] } {
  if (!spans.length) return { sourceStart: delStart, sourceEnd: delEnd, overlapped: [] };
  const prefix = prefixDeltas(spans);
  const startInside = spanAt(spans, delStart);
  const sourceStart =
    startInside && delStart !== startInside.projectedStart
      ? startInside.sourceCharStart
      : delStart + deltaBefore(spans, prefix, delStart);
  const endInside = delEnd !== delStart ? spanAt(spans, Math.max(0, delEnd - 1)) : spanAt(spans, delEnd);
  let sourceEnd: number;
  if (delEnd === delStart) {
    sourceEnd = endInside && delEnd !== endInside.projectedStart && delEnd !== endInside.projectedEnd
      ? endInside.sourceCharEnd
      : delEnd + deltaBefore(spans, prefix, delEnd);
  } else {
    sourceEnd =
      endInside && delEnd !== endInside.projectedEnd && delEnd !== endInside.projectedStart
        ? endInside.sourceCharEnd
        : delEnd + deltaBefore(spans, prefix, delEnd);
  }
  let lo = sourceStart;
  let hi = Math.max(sourceStart, sourceEnd);
  // First span that could overlap: lower bound on projectedEnd > delStart.
  let first: number;
  {
    let l = 0;
    let h = spans.length;
    while (l < h) {
      const mid = (l + h) >> 1;
      if (spans[mid]!.projectedEnd <= delStart) l = mid + 1;
      else h = mid;
    }
    first = l;
  }
  const overlapped: ProjectedSpan[] = [];
  for (let i = first; i < spans.length; i++) {
    const span = spans[i]!;
    const touches =
      delStart === delEnd
        ? span.projectedStart < delStart && delStart < span.projectedEnd
        : span.projectedStart < delEnd && span.projectedEnd > delStart;
    if (!touches) {
      if (span.projectedStart >= delEnd && delStart !== delEnd) break;
      if (span.projectedStart > delStart) break;
      continue;
    }
    overlapped.push(span);
    if (span.sourceCharStart < lo) lo = span.sourceCharStart;
    if (span.sourceCharEnd > hi) hi = span.sourceCharEnd;
  }
  return { sourceStart: lo, sourceEnd: hi, overlapped };
}

export function mapSourceCaretToProjected(sourceCaret: number, spans: readonly ProjectedSpan[]): number {
  let delta = 0;
  for (const span of spans) {
    if (span.sourceCharEnd <= sourceCaret) {
      delta += span.projectedEnd - span.projectedStart - (span.sourceCharEnd - span.sourceCharStart);
    } else break;
  }
  return sourceCaret + delta;
}

/** True when a projected offset sits strictly inside a bound span. */
export function isInsideSpan(spans: readonly ProjectedSpan[], offset: number): boolean {
  return spanAt(spans, offset) !== undefined;
}

export type NewMentionData =
  | { text: string; kind: "participant"; participant_ref: string; syntax?: "qualified" }
  | { text: string; kind: "tool"; tool_ref: string; target: ToolMentionTarget }
  | { text: string; kind: "variable"; section: string; field: string };

function sortedMentions(mentions: readonly PromptMention[]): PromptMention[] {
  return [...mentions].sort((a, b) => a.start - b.start || a.end - b.end);
}

/** Slices source chars and builds explicit byte coordinates with one index. */
function spliceSource(
  sourceBefore: string,
  sourceStart: number,
  sourceEnd: number,
  inserted: string,
): { sourceAfter: string; coords: EditCoordinates } {
  const sourceAfter = sourceBefore.slice(0, sourceStart) + inserted + sourceBefore.slice(sourceEnd);
  const index = createPromptByteIndex(sourceBefore);
  const toByte = (charIndex: number): number => {
    const clamped = Math.max(0, Math.min(charIndex, sourceBefore.length));
    return index.charToByte[clamped]! >= 0
      ? index.charToByte[clamped]!
      : charToByteOffset(sourceBefore, clamped);
  };
  const beforeStart = toByte(sourceStart);
  const beforeEnd = toByte(sourceEnd);
  const insertBytes = byteLength(inserted);
  return {
    sourceAfter,
    coords: { beforeStart, beforeEnd, afterStart: beforeStart, afterEnd: beforeStart + insertBytes },
  };
}

function cloneMention(mention: PromptMention): PromptMention {
  return mention.kind === "tool" ? { ...mention, target: { ...mention.target } } : { ...mention };
}

/** Semantic equality: same ranges, text, and kind-specific identity. */
export function mentionsEqual(a: readonly PromptMention[], b: readonly PromptMention[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    const x = a[i]!;
    const y = b[i]!;
    if (x.start !== y.start || x.end !== y.end || x.text !== y.text || x.kind !== y.kind) return false;
    if (x.kind === "participant" && y.kind === "participant") {
      if (x.participant_ref !== y.participant_ref) return false;
      if (x.syntax !== y.syntax) return false;
    } else if (x.kind === "tool" && y.kind === "tool") {
      if (x.tool_ref !== y.tool_ref || !sameToolTarget(x.target, y.target)) return false;
    } else if (x.kind === "variable" && y.kind === "variable") {
      if (x.section !== y.section || x.field !== y.field) return false;
    } else return false;
  }
  return true;
}

export type PromptHistory = { entries: { prompt: string; mentions: PromptMention[] }[]; index: number };

export function createPromptHistory(prompt: string, mentions: readonly PromptMention[]): PromptHistory {
  return { entries: [{ prompt, mentions: mentions.map(cloneMention) }], index: 0 };
}

/** Bounded history that ignores semantically identical commits. */
export function recordPromptHistory(history: PromptHistory, prompt: string, mentions: readonly PromptMention[]): void {
  const current = history.entries[history.index];
  if (current && current.prompt === prompt && mentionsEqual(current.mentions, mentions)) return;
  history.entries.splice(history.index + 1);
  history.entries.push({ prompt, mentions: mentions.map(cloneMention) });
  if (history.entries.length > 100) history.entries.shift();
  history.index = history.entries.length - 1;
}

/**
 * Applies a projected-text edit (already derived from beforeinput selection)
 * to the stored source + metadata. Untouched spans keep their original
 * source text and byte offsets (shifted only). Changed ranges are passed as
 * explicit byte coordinates so duplicate equal spans map by position.
 */
export function applyProjectedEdit(options: {
  sourceBefore: string;
  mentionsBefore: readonly PromptMention[];
  spansBefore: readonly ProjectedSpan[];
  projectedBefore: string;
  preStart: number;
  preEnd: number;
  inputType: string;
  projectedAfter: string;
  isReadable: Readable;
}): { prompt: string; mentions: PromptMention[]; sourceCaret: number } {
  const { sourceBefore, mentionsBefore, spansBefore, projectedBefore, preStart, preEnd, inputType, projectedAfter, isReadable } = options;
  const edit = deriveProjectedEdit(projectedBefore, projectedAfter, preStart, preEnd, inputType);
  const mapped = mapProjectedRangeToSource(spansBefore, edit.delStart, edit.delEnd);
  const { sourceAfter, coords } = spliceSource(sourceBefore, mapped.sourceStart, mapped.sourceEnd, edit.inserted);
  const mentions = rebindAfterEdit(sourceBefore, sourceAfter, mentionsBefore, isReadable, coords);
  return { prompt: sourceAfter, mentions, sourceCaret: mapped.sourceStart + edit.inserted.length };
}

/**
 * Applies a textarea edit (normalized LF coordinates) to the stored source
 * that keeps authored CRLF/CR. Derives the normalized deletion/insertion,
 * re-bases the deleted range to denormalized projected coordinates, then
 * delegates to the projected mapping so the original pair survives
 * unrelated edits and caret math stays in textarea coordinates.
 */
export function applyTextareaEdit(options: {
  sourceBefore: string;
  mentionsBefore: readonly PromptMention[];
  spansBefore: readonly ProjectedSpan[];
  projectedBefore: string;
  normalizedBefore: string;
  preStartNorm: number;
  preEndNorm: number;
  inputType: string;
  normalizedAfter: string;
  isReadable: Readable;
  getDisplayLabel?: (mention: PromptMention) => string;
}): { prompt: string; mentions: PromptMention[]; sourceCaret: number; normalizedCaret: number } {
  const {
    sourceBefore,
    mentionsBefore,
    spansBefore,
    projectedBefore,
    normalizedBefore,
    preStartNorm,
    preEndNorm,
    inputType,
    normalizedAfter,
    isReadable,
    getDisplayLabel,
  } = options;
  const normEdit = deriveProjectedEdit(normalizedBefore, normalizedAfter, preStartNorm, preEndNorm, inputType);
  const projDelStart = normalizedToProjectedOffset(projectedBefore, normEdit.delStart);
  const projDelEnd = normalizedToProjectedOffset(projectedBefore, normEdit.delEnd);
  const projectedAfterDenorm =
    projectedBefore.slice(0, projDelStart) + normEdit.inserted + projectedBefore.slice(projDelEnd);
  const preStartProj = normalizedToProjectedOffset(projectedBefore, preStartNorm);
  const preEndProj = normalizedToProjectedOffset(projectedBefore, preEndNorm);
  const result = applyProjectedEdit({
    sourceBefore,
    mentionsBefore,
    spansBefore,
    projectedBefore,
    preStart: preStartProj,
    preEnd: preEndProj,
    inputType,
    projectedAfter: projectedAfterDenorm,
    isReadable,
  });
  const nextModel = projectPrompt(result.prompt, result.mentions, getDisplayLabel);
  const projCaret = mapSourceCaretToProjected(result.sourceCaret, nextModel.spans);
  return { ...result, normalizedCaret: projectedToNormalizedOffset(nextModel.projected, projCaret) };
}

/**
 * Inserts authored mention text at the current projected selection.
 * Used by the toolbar/listbox so insertion never depends on prefix/suffix
 * text search and never deletes the character after the caret.
 */
export function insertMentionAtProjectedSelection(options: {
  sourceBefore: string;
  mentionsBefore: readonly PromptMention[];
  spansBefore: readonly ProjectedSpan[];
  selStart: number;
  selEnd: number;
  authored: string;
  mention: NewMentionData;
  trailingSpace?: boolean;
}): { prompt: string; mentions: PromptMention[]; sourceCaret: number } {
  const { sourceBefore, mentionsBefore, spansBefore, selStart, selEnd, authored, mention, trailingSpace } = options;
  const a = Math.max(0, Math.min(selStart, selEnd));
  const b = Math.max(selStart, selEnd);
  const mapped = mapProjectedRangeToSource(spansBefore, a, b);
  const previous = sourceBefore[mapped.sourceStart - 1] ?? "";
  const needsSpace = isEscaped(sourceBefore, mapped.sourceStart) || (mention.kind === "participant" && /[A-Za-z0-9._%+-]/.test(previous));
  const prefix = needsSpace ? " " : "";
  let inserted = prefix + authored;
  const following = sourceBefore[mapped.sourceEnd];
  if (trailingSpace && !(following === " " || following === "\n" || following === "\r" || following === "\t")) {
    inserted += " ";
  }
  const { sourceAfter, coords } = spliceSource(sourceBefore, mapped.sourceStart, mapped.sourceEnd, inserted);
  const mentionStart = coords.beforeStart + prefix.length;
  const authoredBytes = byteLength(authored);
  const mentionByte: PromptMention =
    mention.kind === "participant"
      ? { start: mentionStart, end: mentionStart + authoredBytes, text: authored, kind: mention.kind, participant_ref: mention.participant_ref, ...(mention.syntax === undefined ? {} : { syntax: mention.syntax }) }
      : mention.kind === "tool"
        ? { start: mentionStart, end: mentionStart + authoredBytes, text: authored, kind: mention.kind, tool_ref: mention.tool_ref, target: { ...mention.target } }
        : { start: mentionStart, end: mentionStart + authoredBytes, text: authored, kind: mention.kind, section: mention.section, field: mention.field };
  // Explicit coordinates already drop overlapped bindings by position.
  const kept = remapMentions(sourceBefore, sourceAfter, mentionsBefore, coords).kept;
  return { prompt: sourceAfter, mentions: sortedMentions([...kept, mentionByte]), sourceCaret: mapped.sourceStart + inserted.length };
}

/** Drops one stale occurrence but keeps its characters as literal prose. */
export function detachMention(
  source: string,
  mentions: readonly PromptMention[],
  target: PromptMention,
): { prompt: string; mentions: PromptMention[] } {
  const kept = [...mentions]
    .sort((a, b) => a.start - b.start || a.end - b.end)
    .filter((mention) => !(mention.start === target.start && mention.end === target.end && mention.text === target.text));
  return { prompt: source, mentions: kept };
}

/**
 * Builds clipboard text for a normalized-textarea selection: any bound chip
 * the selection touches (even partially at an edge) contributes its full
 * authored Markdown token, so a copied chip pastes back as the same source
 * spelling instead of a bare display label.
 */
export function selectedAuthoredText(
  normalized: string,
  spans: readonly ProjectedSpan[],
  selStart: number,
  selEnd: number,
): string {
  const a = Math.max(0, Math.min(selStart, selEnd));
  const b = Math.min(normalized.length, Math.max(selStart, selEnd));
  if (b <= a) return "";
  let out = "";
  let cursor = a;
  for (const span of spans) {
    if (span.projectedEnd <= a || span.projectedStart >= b) continue;
    if (span.projectedStart > cursor) out += normalized.slice(cursor, span.projectedStart);
    out += span.mention.text;
    cursor = span.projectedEnd;
  }
  if (cursor < b) out += normalized.slice(cursor, b);
  return out;
}
