import type { PromptMention, ToolMentionTarget } from "./types";
import { literalRanges, type MarkdownDoc } from "./prompt-markdown";

/** A mention positioned with UTF-16 code-unit offsets for editor caret math. */
export type CharMention =
  | { start: number; end: number; text: string; kind: "participant"; participant_ref: string; syntax?: "qualified" }
  | { start: number; end: number; text: string; kind: "variable"; section: string; field: string }
  | { start: number; end: number; text: string; kind: "tool"; tool_ref: string; target: ToolMentionTarget };

/** A variable-only caret mention returned by the variable scanner. */
export type VariableCharMention = Extract<CharMention, { kind: "variable" }>;

/** Decides whether a complete variable reference is currently readable by the owning agent. */
export type Readable = (section: string, field: string) => boolean;

/** An open picker trigger: char offset of the trigger plus the raw text after it. */
export type Trigger = { start: number; query: string };

/** Explicit byte coordinates for an edit. All offsets are UTF-8 bytes. */
export type EditCoordinates = {
  beforeStart: number;
  beforeEnd: number;
  afterStart: number;
  afterEnd: number;
};

const encoder = new TextEncoder();

export function byteLength(text: string): number {
  return encoder.encode(text).length;
}

/** UTF-16 offset to UTF-8 offset. */
export function charToByteOffset(text: string, charIndex: number): number {
  return encoder.encode(text.slice(0, charIndex)).length;
}

/** True when the string contains a lone surrogate and is not valid UTF-8. */
export function hasUnpairedSurrogates(text: string): boolean {
  return /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(text);
}

function utf8LengthOfCodePoint(codePoint: number): number {
  if (codePoint <= 0x7f) return 1;
  if (codePoint <= 0x7ff) return 2;
  if (codePoint <= 0xffff) return 3;
  return 4;
}

/** Byte/char offset lookup for a prompt. */
export type PromptByteIndex = {
  text: string;
  bytes: Uint8Array;
  charToByte: number[];
  byteToChar: Map<number, number>;
  total: number;
};

export function createPromptByteIndex(text: string): PromptByteIndex {
  const bytes = encoder.encode(text);
  const charToByte: number[] = new Array(text.length + 1);
  let byteIdx = 0;
  let utf16Idx = 0;
  for (const ch of text) {
    charToByte[utf16Idx] = byteIdx;
    if (ch.length === 2) charToByte[utf16Idx + 1] = -1;
    byteIdx += utf8LengthOfCodePoint(ch.codePointAt(0)!);
    utf16Idx += ch.length;
  }
  charToByte[text.length] = bytes.length;
  const byteToChar = new Map<number, number>();
  for (let i = 0; i < charToByte.length; i++) {
    const b = charToByte[i]!;
    if (b >= 0 && !byteToChar.has(b)) byteToChar.set(b, i);
  }
  return { text, bytes, charToByte, byteToChar, total: bytes.length };
}

function toByteSafe(index: PromptByteIndex, charIndex: number): number {
  const mapped = index.charToByte[charIndex];
  if (mapped !== undefined && mapped >= 0) return mapped;
  return charToByteOffset(index.text, charIndex);
}

/** Converts caret-friendly mentions to stored byte offsets. */
export function toByteMentions(prompt: string, mentions: readonly CharMention[]): PromptMention[] {
  if (!mentions.length) return [];
  const index = createPromptByteIndex(prompt);
  return mentions.map((mention) => {
    const start = toByteSafe(index, mention.start);
    const end = toByteSafe(index, mention.end);
    if (mention.kind === "participant") {
      return mention.syntax === "qualified"
        ? { start, end, text: mention.text, kind: mention.kind, syntax: "qualified" as const, participant_ref: mention.participant_ref }
        : { start, end, text: mention.text, kind: mention.kind, participant_ref: mention.participant_ref };
    }
    if (mention.kind === "variable") {
      return { start, end, text: mention.text, kind: mention.kind, section: mention.section, field: mention.field };
    }
    return { start, end, text: mention.text, kind: mention.kind, tool_ref: mention.tool_ref, target: { ...mention.target } };
  });
}

const DOT_SAFE = /^[A-Za-z0-9_-]{1,128}$/;
const SECTION_PATTERN = "[A-Za-z0-9_-]{1,128}";
const DOT_FIELD_PATTERN = "[A-Za-z0-9_-]{1,128}";
const BRACKET_FIELD_PATTERN = '"(?:[^"\\\\\\n\\r]|\\\\.)*"';

export function formatVariableReference(section: string, field: string): string {
  return DOT_SAFE.test(field) ? `{{${section}.${field}}}` : `{{${section}[${JSON.stringify(field)}]}}`;
}

/** Canonical typed participant token for a qualified binding. */
export function formatParticipantReference(ref: string): string {
  return `@participant:${ref}`;
}

/** Canonical typed tool token for a bound tool alias. */
export function formatToolReference(ref: string): string {
  return `@tool:${ref}`;
}

/** Returns the ref when text is exactly the qualified participant token. */
export function parseParticipantReference(text: string): string | undefined {
  const match = /^@participant:([A-Za-z0-9_-]{1,128})$/.exec(text);
  return match ? match[1] : undefined;
}

/** Returns the alias when text is exactly a typed tool token. */
export function parseToolReference(text: string): string | undefined {
  const match = /^@tool:([A-Za-z0-9_-]{1,128})$/.exec(text);
  return match ? match[1] : undefined;
}

export function parseVariableReference(text: string): { section: string; field: string } | undefined {
  const match = new RegExp(
    `^\\{\\{\\s*(${SECTION_PATTERN})\\s*(?:\\.\\s*(${DOT_FIELD_PATTERN})\\s*|\\[\\s*(${BRACKET_FIELD_PATTERN})\\s*\\]\\s*)\\}\\}$`,
  ).exec(text);
  if (!match) return undefined;
  const section = match[1]!;
  if (match[2] !== undefined) return { section, field: match[2] };
  try {
    const field: unknown = JSON.parse(match[3]!);
    if (typeof field !== "string" || field.length === 0) return undefined;
    if (/[\n\r\0]/.test(field) || hasUnpairedSurrogates(field)) return undefined;
    return { section, field };
  } catch {
    return undefined;
  }
}

/** Canonical spelling for the reference (no stray spaces, dot vs bracket). */
export function isCanonicalVariableReference(text: string, section: string, field: string): boolean {
  return text === formatVariableReference(section, field);
}

type Range = { start: number; end: number };

function overlaps(ranges: readonly Range[], start: number, end: number): boolean {
  return ranges.some((range) => start < range.end && end > range.start);
}

function contains(ranges: readonly Range[], position: number): boolean {
  return ranges.some((range) => position >= range.start && position < range.end);
}

/** Counts backslashes immediately before the offset; odd means the trigger is escaped. */
export function isEscaped(prompt: string, offset: number): boolean {
  let count = 0;
  for (let index = offset - 1; index >= 0 && prompt[index] === "\\"; index--) count++;
  return count % 2 === 1;
}

/** Char-space literal ranges from the shared Markdown parser. */
export function findLiteralRanges(prompt: string): Range[] {
  return literalRanges(prompt);
}

/** Byte-space literal ranges for source validation, computed in one pass. */
export function literalByteRanges(prompt: string): Range[] {
  if (!prompt) return [];
  const literals = literalRanges(prompt);
  if (!literals.length) return [];
  const index = createPromptByteIndex(prompt);
  return literals.map((range) => ({
    start: toByteSafe(index, range.start),
    end: toByteSafe(index, range.end),
  }));
}

const VARIABLE_SCAN = new RegExp(
  `\\{\\{\\s*${SECTION_PATTERN}\\s*(?:\\.\\s*${DOT_FIELD_PATTERN}\\s*|\\[\\s*${BRACKET_FIELD_PATTERN}\\s*\\]\\s*)\\}\\}`,
  "g",
);

/** Every syntactically complete variable reference outside literal regions. */
export function scanVariableCandidates(prompt: string, doc?: MarkdownDoc): VariableCharMention[] {
  const literals = doc ? doc.ranges : literalRanges(prompt);
  const candidates: VariableCharMention[] = [];
  for (const match of prompt.matchAll(VARIABLE_SCAN)) {
    const start = match.index ?? 0;
    const end = start + match[0]!.length;
    if (overlaps(literals, start, end) || isEscaped(prompt, start)) continue;
    const parsed = parseVariableReference(match[0]!);
    if (!parsed) continue;
    candidates.push({ start, end, text: match[0]!, kind: "variable", section: parsed.section, field: parsed.field });
  }
  return candidates;
}

/** Complete references the owning agent can read become bindings; everything else stays literal. */
export function bindVariableMentions(prompt: string, isReadable: Readable): VariableCharMention[] {
  return scanVariableCandidates(prompt).filter((candidate) => isReadable(candidate.section, candidate.field));
}

const EMAIL_LOCAL = /[A-Za-z0-9._%+-]/;

/**
 * Finds an @ trigger for the transfer picker. Prose queries keep spaces and
 * periods up to the caret so "@billing l" and long dotted names stay open;
 * an @ counts only when not escaped, not inside an email address, and not
 * inside a Markdown literal range. Full delete back to "@" yields an empty
 * query rather than closing the picker.
 */
export function findParticipantTrigger(prompt: string, caret: number, doc?: MarkdownDoc): Trigger | undefined {
  const clamped = Math.max(0, Math.min(caret, prompt.length));
  const at = prompt.lastIndexOf("@", clamped - 1);
  if (at < 0 || at >= clamped) return undefined;
  if (isEscaped(prompt, at)) return undefined;
  if (at > 0 && EMAIL_LOCAL.test(prompt[at - 1]!)) return undefined;
  const query = prompt.slice(at + 1, clamped);
  if (query.includes("@") || query.includes("\n") || query.includes("\r")) return undefined;
  if (overlaps(doc ? doc.ranges : literalRanges(prompt), at, clamped)) return undefined;
  return { start: at, query };
}

/** Finds a {{ trigger for the variable picker when no closing }} precedes the caret. */
export function findVariableTrigger(prompt: string, caret: number, doc?: MarkdownDoc): Trigger | undefined {
  const clamped = Math.max(0, Math.min(caret, prompt.length));
  const head = prompt.slice(0, clamped);
  const openIndex = head.lastIndexOf("{{");
  if (openIndex < 0) return undefined;
  const query = head.slice(openIndex + 2);
  if (query.includes("}}") || query.includes("{{") || query.includes("\n") || query.length > 256) return undefined;
  if (byteLength(query) > 512) return undefined;
  if (isEscaped(prompt, openIndex)) return undefined;
  if (contains(doc ? doc.ranges : literalRanges(prompt), openIndex)) return undefined;
  return { start: openIndex, query };
}

function sortedMentions<T extends { start: number; end: number }>(mentions: readonly T[]): T[] {
  return [...mentions].sort((a, b) => a.start - b.start || a.end - b.end);
}

function commonPrefix(a: string, b: string): number {
  let index = 0;
  while (index < a.length && index < b.length && a[index] === b[index]) index++;
  return index;
}

function commonSuffix(a: string, b: string, prefix: number): number {
  let length = 0;
  while (length + prefix < a.length && length + prefix < b.length && a[a.length - 1 - length] === b[b.length - 1 - length]) length++;
  return length;
}

/** Carries stored byte mentions across a text edit; mentions touched by the edit are dropped. */
export function remapMentions(
  before: string,
  after: string,
  carried: readonly PromptMention[],
  edit?: EditCoordinates,
): { kept: PromptMention[]; changedStart: number; changedEnd: number } {
  const afterIndex = createPromptByteIndex(after);
  let keepEnd: number;
  let shiftStart: number;
  let delta: number;
  let changedStart: number;
  let changedEnd: number;
  if (edit) {
    // Explicit coordinates win even when before and after text are equal:
    // selection edits must drop overlapped bindings by position, not by text.
    keepEnd = edit.beforeStart;
    shiftStart = edit.beforeEnd;
    delta = edit.afterEnd - edit.afterStart - (edit.beforeEnd - edit.beforeStart);
    changedStart = edit.afterStart;
    changedEnd = edit.afterEnd;
  } else {
    const prefix = commonPrefix(before, after);
    const suffix = commonSuffix(before, after, prefix);
    const beforeIndex = createPromptByteIndex(before);
    const prefixBytes = toByteSafe(beforeIndex, prefix);
    const beforeSuffixChar = before.length - suffix;
    const afterSuffixChar = after.length - suffix;
    const suffixStartBefore = toByteSafe(beforeIndex, beforeSuffixChar);
    const suffixStartAfter = toByteSafe(afterIndex, afterSuffixChar);
    keepEnd = prefixBytes;
    shiftStart = suffixStartBefore;
    delta = suffixStartAfter - suffixStartBefore;
    changedStart = prefixBytes;
    changedEnd = suffixStartAfter;
  }
  const kept: PromptMention[] = [];
  for (const mention of sortedMentions(carried)) {
    let start = mention.start;
    let end = mention.end;
    if (mention.end <= keepEnd) {
      // Unchanged prefix: keep byte-identical ranges.
    } else if (mention.start >= shiftStart) {
      start += delta;
      end += delta;
    } else {
      continue;
    }
    if (start < 0 || end > afterIndex.total || start >= end) continue;
    const charStart = afterIndex.byteToChar.get(start);
    const charEnd = afterIndex.byteToChar.get(end);
    if (charStart === undefined || charEnd === undefined) continue;
    if (afterIndex.text.slice(charStart, charEnd) !== mention.text) continue;
    if (mention.kind === "participant") {
      kept.push(mention.syntax === "qualified"
        ? { start, end, text: mention.text, kind: mention.kind, syntax: "qualified" as const, participant_ref: mention.participant_ref }
        : { start, end, text: mention.text, kind: mention.kind, participant_ref: mention.participant_ref });
    } else if (mention.kind === "variable") {
      kept.push({ start, end, text: mention.text, kind: mention.kind, section: mention.section, field: mention.field });
    } else {
      kept.push({ start, end, text: mention.text, kind: mention.kind, tool_ref: mention.tool_ref, target: { ...mention.target } });
    }
  }
  return { kept, changedStart, changedEnd };
}

/** Recomputes mentions after a text edit. Fresh canonical variables bind only inside the edited region. */
export function rebindAfterEdit(
  before: string,
  after: string,
  carried: readonly PromptMention[],
  _isReadable: Readable,
  edit?: EditCoordinates,
): PromptMention[] {
  // Fresh canonical variables bind even when unreadable so validation can report them.
  const { kept, changedStart, changedEnd } = remapMentions(before, after, carried, edit);
  const afterIndex = createPromptByteIndex(after);
  const toByte = (charIndex: number): number => toByteSafe(afterIndex, charIndex);
  const fresh = scanVariableCandidates(after).filter((candidate) => {
    if (!isCanonicalVariableReference(candidate.text, candidate.section, candidate.field)) return false;
    const start = toByte(candidate.start);
    const end = toByte(candidate.end);
    if (start >= changedEnd || end <= changedStart) return false;
    return !overlaps(kept, start, end);
  });
  const freshByte: PromptMention[] = fresh.map((candidate) => ({
    start: toByte(candidate.start),
    end: toByte(candidate.end),
    text: candidate.text,
    kind: candidate.kind,
    section: candidate.section,
    field: candidate.field,
  }));
  return sortedMentions([...kept, ...freshByte]);
}

/**
 * Rewrites bound variable references after a section or field rename, keeping
 * participant bindings in place and recomputing every affected range.
 */
export function repointVariableMentions(
  prompt: string,
  mentions: readonly PromptMention[],
  match: (mention: PromptMention) => boolean,
  update: { section?: string; field?: string },
): { prompt: string; mentions: PromptMention[] } {
  if (!mentions.some(match)) return { prompt, mentions: [...mentions] };
  const bytes = encoder.encode(prompt);
  const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
  const pieces: string[] = [];
  let cursor = 0;
  let shift = 0;
  const rebuilt = sortedMentions(mentions).map((mention) => {
    if (!Number.isSafeInteger(mention.start) || !Number.isSafeInteger(mention.end) ||
        mention.start < cursor || mention.end <= mention.start || mention.end > bytes.length ||
        decoder.decode(bytes.subarray(mention.start, mention.end)) !== mention.text) {
      throw new Error("Repair stale prompt mentions before renaming this variable.");
    }
    const start = mention.start + shift;
    pieces.push(decoder.decode(bytes.subarray(cursor, mention.start)));
    cursor = mention.end;
    if (mention.kind !== "variable" || !match(mention)) {
      pieces.push(mention.text);
      return { ...mention, start, end: mention.end + shift };
    }
    const section = update.section ?? mention.section;
    const field = update.field ?? mention.field;
    const text = formatVariableReference(section, field);
    const end = start + byteLength(text);
    shift = end - mention.end;
    pieces.push(text);
    return { ...mention, section, field, text, start, end };
  });
  pieces.push(decoder.decode(bytes.subarray(cursor)));
  return { prompt: pieces.join(""), mentions: rebuilt };
}

/**
 * Rewrites bound tool occurrences after an intentional alias rename, keeping
 * every other binding byte-identical and recomputing affected ranges.
 * Stale ranges throw so the caller keeps the whole edit transactional.
 */
export function repointToolMentions(
  prompt: string,
  mentions: readonly PromptMention[],
  match: (mention: PromptMention) => boolean,
  update: { tool_ref?: string; target?: ToolMentionTarget },
): { prompt: string; mentions: PromptMention[] } {
  if (!mentions.some(match)) return { prompt, mentions: [...mentions] };
  const bytes = encoder.encode(prompt);
  const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
  const pieces: string[] = [];
  let cursor = 0;
  let shift = 0;
  const rebuilt = sortedMentions(mentions).map((mention) => {
    if (!Number.isSafeInteger(mention.start) || !Number.isSafeInteger(mention.end) ||
        mention.start < cursor || mention.end <= mention.start || mention.end > bytes.length ||
        decoder.decode(bytes.subarray(mention.start, mention.end)) !== mention.text) {
      throw new Error("Repair stale prompt mentions before renaming this tool.");
    }
    const start = mention.start + shift;
    pieces.push(decoder.decode(bytes.subarray(cursor, mention.start)));
    cursor = mention.end;
    if (mention.kind !== "tool" || !match(mention)) {
      pieces.push(mention.text);
      return { ...mention, start, end: mention.end + shift };
    }
    const tool_ref = update.tool_ref ?? mention.tool_ref;
    const target = update.target ? { ...update.target } : { ...mention.target };
    const text = formatToolReference(tool_ref);
    const end = start + byteLength(text);
    shift = end - mention.end;
    pieces.push(text);
    return { ...mention, tool_ref, target, text, start, end };
  });
  pieces.push(decoder.decode(bytes.subarray(cursor)));
  return { prompt: pieces.join(""), mentions: rebuilt };
}
