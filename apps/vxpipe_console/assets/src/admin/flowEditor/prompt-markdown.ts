export type MarkdownRange = { start: number; end: number };

/**
 * A parsed prompt: the truncated source plus sorted disjoint literal ranges.
 * Parse once with `parseMarkdown` and reuse for many suppression checks.
 */
export type MarkdownDoc = { source: string; ranges: MarkdownRange[] };

const MAX_PROMPT_BYTES = 32_768;
const encoder = new TextEncoder();

function byteLength(text: string): number {
  return encoder.encode(text).length;
}

/** Longest UTF-16 prefix whose UTF-8 encoding fits in the byte budget. */
function truncatePrefix(prompt: string): string {
  if (byteLength(prompt) <= MAX_PROMPT_BYTES) return prompt;
  let bytes = 0;
  let end = 0;
  for (const ch of prompt) {
    const size = byteLength(ch);
    if (bytes + size > MAX_PROMPT_BYTES) break;
    bytes += size;
    end += ch.length;
  }
  return prompt.slice(0, end);
}

function isEscaped(prompt: string, offset: number): boolean {
  let count = 0;
  for (let index = offset - 1; index >= 0 && prompt[index] === "\\"; index--) count++;
  return count % 2 === 1;
}

function isEmailLocal(ch: string | undefined): boolean {
  return ch !== undefined && /[A-Za-z0-9._%+-]/.test(ch);
}

/** A mention trigger is `@` or the opening `{{` of a variable reference. */
function isMentionTrigger(prompt: string, start: number): boolean {
  const c = prompt[start];
  if (c === "@") return true;
  if (c === "{" && prompt[start + 1] === "{") return true;
  return false;
}

function overlapsSorted(ranges: readonly MarkdownRange[], start: number, end: number): boolean {
  // Binary search for the first range with end > start.
  let lo = 0;
  let hi = ranges.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (ranges[mid]!.end <= start) lo = mid + 1;
    else hi = mid;
  }
  for (let i = lo; i < ranges.length; i++) {
    const range = ranges[i]!;
    if (range.start >= end) break;
    if (start < range.end && end > range.start) return true;
  }
  return false;
}

/** Monotonic cursor: skip ranges ending at or before pos. */
function advanceIdx(ranges: readonly MarkdownRange[], idx: number, pos: number): number {
  while (idx < ranges.length && ranges[idx]!.end <= pos) idx++;
  return idx;
}

function countLeadingSpaces(line: string): number {
  let count = 0;
  while (count < line.length && line[count] === " ") count++;
  return count;
}

function countRun(line: string, pos: number, ch: string): number {
  let count = 0;
  while (pos + count < line.length && line[pos + count] === ch) count++;
  return count;
}

function restBlank(line: string, start: number): boolean {
  for (let i = start; i < line.length; i++) {
    const c = line[i]!;
    if (c !== " " && c !== "\t" && c !== "\r") return false;
  }
  return true;
}

function parseFenceLine(line: string): { char: string; width: number } | undefined {
  const indent = countLeadingSpaces(line);
  if (indent > 3 || indent >= line.length) return undefined;
  const char = line[indent]!;
  if (char !== "`" && char !== "~") return undefined;
  const width = countRun(line, indent, char);
  if (width < 3) return undefined;
  return { char, width };
}

function mergeSorted(left: readonly MarkdownRange[], right: readonly MarkdownRange[]): MarkdownRange[] {
  const out: MarkdownRange[] = [];
  let i = 0;
  let j = 0;
  const push = (range: MarkdownRange): void => {
    const last = out[out.length - 1];
    if (last && range.start < last.end) {
      if (range.end > last.end) last.end = range.end;
    } else {
      out.push({ start: range.start, end: range.end });
    }
  };
  while (i < left.length && j < right.length) {
    if (left[i]!.start <= right[j]!.start) push(left[i++]!);
    else push(right[j++]!);
  }
  while (i < left.length) push(left[i++]!);
  while (j < right.length) push(right[j++]!);
  return out;
}

function fencedRanges(source: string): MarkdownRange[] {
  const ranges: MarkdownRange[] = [];
  const lines = source.split("\n");
  let offset = 0;
  let open: { char: string; width: number; start: number } | null = null;

  for (const line of lines) {
    const lineStart = offset;
    const lineEnd = offset + line.length;
    const fence = parseFenceLine(line);

    if (fence) {
      const indent = countLeadingSpaces(line);
      if (open === null) {
        const rest = line.slice(indent + fence.width);
        if (!(fence.char === "`" && rest.includes("`"))) {
          open = { char: fence.char, width: fence.width, start: lineStart };
        }
      } else if (fence.char === open.char && fence.width >= open.width && restBlank(line, indent + fence.width)) {
        ranges.push({ start: open.start, end: lineEnd });
        open = null;
      }
    }

    offset = lineEnd + 1;
  }

  if (open !== null) ranges.push({ start: open.start, end: source.length });
  return ranges.sort((a, b) => a.start - b.start);
}

function runLengthAt(source: string, pos: number, ch: string): number {
  let count = 0;
  while (pos + count < source.length && source[pos + count] === ch) count++;
  return count;
}

function findClosingRun(
  source: string,
  fenced: readonly MarkdownRange[],
  fencedIdx: number,
  from: number,
  width: number,
): number | undefined {
  let pos = from;
  let idx = advanceIdx(fenced, fencedIdx, pos);
  while (pos < source.length) {
    idx = advanceIdx(fenced, idx, pos);
    if (idx < fenced.length) {
      const f = fenced[idx]!;
      if (pos >= f.start && pos < f.end) return undefined;
    }
    if (source[pos] === "`" && (pos === 0 || source[pos - 1] !== "`")) {
      const run = runLengthAt(source, pos, "`");
      // Backslash escapes are literal inside code spans, so any equal-width
      // run closes, even one preceded by a backslash.
      if (run === width) return pos;
      pos += run;
    } else {
      pos++;
    }
  }
  return undefined;
}

// A blank line (or whitespace-only line) inside the span breaks it, while a
// single newline is fine. CRLF counts as one line ending; matching consumes
// it atomically so a single CRLF never reads as two breaks.
function lineBreakLen(source: string, pos: number): number {
  if (pos >= source.length) return 0;
  const c = source[pos]!;
  if (c === "\r") return source[pos + 1] === "\n" ? 2 : 1;
  if (c === "\n") return 1;
  return 0;
}

function skipInlineSpaces(source: string, pos: number): number {
  while (pos < source.length && (source[pos] === " " || source[pos] === "\t")) pos++;
  return pos;
}

function blankLineInside(inner: string): boolean {
  let pos = 0;
  while (pos < inner.length) {
    const len = lineBreakLen(inner, pos);
    if (len === 0) {
      pos++;
      continue;
    }
    const after = skipInlineSpaces(inner, pos + len);
    if (lineBreakLen(inner, after) > 0) return true;
    pos += len;
  }
  return false;
}

function paragraphBreakLen(source: string, pos: number): number {
  const len1 = lineBreakLen(source, pos);
  if (len1 === 0) return 0;
  const second = skipInlineSpaces(source, pos + len1);
  const len2 = lineBreakLen(source, second);
  if (len2 === 0) return 0;
  return second + len2 - pos;
}

function inlineRanges(source: string, fenced: readonly MarkdownRange[]): MarkdownRange[] {
  const ranges: MarkdownRange[] = [];
  let fIdx = 0;
  let pos = 0;
  while (pos < source.length) {
    fIdx = advanceIdx(fenced, fIdx, pos);
    if (fIdx < fenced.length) {
      const f = fenced[fIdx]!;
      if (pos >= f.start && pos < f.end) {
        pos = f.end;
        continue;
      }
    }
    if (source[pos] === "`" && (pos === 0 || source[pos - 1] !== "`")) {
      if (isEscaped(source, pos)) {
        pos += runLengthAt(source, pos, "`");
        continue;
      }
      const width = runLengthAt(source, pos, "`");
      const close = findClosingRun(source, fenced, fIdx, pos + width, width);
      if (close === undefined) {
        pos += width;
        continue;
      }
      const inner = source.slice(pos + width, close);
      if (inner.length > 0 && inner.trim() !== "" && !blankLineInside(inner)) {
        ranges.push({ start: pos, end: close + width });
        pos = close + width;
        continue;
      }
      pos += width;
      continue;
    }
    pos++;
  }
  return ranges.sort((a, b) => a.start - b.start);
}

function skipSpaces(source: string, pos: number): number {
  while (pos < source.length && (source[pos] === " " || source[pos] === "\t")) pos++;
  return pos;
}

function findAngleEnd(source: string, pos: number): number | undefined {
  while (pos < source.length) {
    const c = source[pos]!;
    if (c === "\n" || c === "\r") return undefined;
    if (c === "\\" && pos + 1 < source.length) {
      pos += 2;
      continue;
    }
    if (c === ">") return pos;
    pos++;
  }
  return undefined;
}

function findQuotedEnd(source: string, pos: number, quote: string): number | undefined {
  while (pos < source.length) {
    const c = source[pos]!;
    if (c === "\n" || c === "\r") return undefined;
    if (c === "\\" && pos + 1 < source.length) {
      pos += 2;
      continue;
    }
    if (c === quote) return pos;
    pos++;
  }
  return undefined;
}

function findParenTitleEnd(source: string, pos: number): number | undefined {
  while (pos < source.length) {
    const c = source[pos]!;
    if (c === "\n" || c === "\r") return undefined;
    if (c === "\\" && pos + 1 < source.length) {
      pos += 2;
      continue;
    }
    if (c === ")") return pos;
    pos++;
  }
  return undefined;
}

function checkClose(source: string, pos: number): number | undefined {
  const after = skipSpaces(source, pos);
  return after < source.length && source[after] === ")" ? after : undefined;
}

function validateLinkTail(source: string, pos: number): number | undefined {
  const after = skipSpaces(source, pos);
  if (after >= source.length) return undefined;
  const c = source[after]!;
  if (c === ")") return after;
  if (c === '"' || c === "'") {
    const end = findQuotedEnd(source, after + 1, c);
    return end === undefined ? undefined : checkClose(source, end + 1);
  }
  if (c === "(") {
    const end = findParenTitleEnd(source, after + 1);
    return end === undefined ? undefined : checkClose(source, end + 1);
  }
  return undefined;
}

function parseLink(
  source: string,
  destStart: number,
): { urlStart: number; urlEnd: number; close: number } | undefined {
  const start = skipSpaces(source, destStart);
  if (start >= source.length) return undefined;
  if (source[start] === "<") {
    const gt = findAngleEnd(source, start + 1);
    if (gt === undefined) return undefined;
    const after = skipSpaces(source, gt + 1);
    if (after >= source.length) return undefined;
    if (source[after] === ")") {
      return { urlStart: start + 1, urlEnd: gt, close: after };
    }
    const ac = source[after]!;
    if (ac === '"' || ac === "'") {
      const end = findQuotedEnd(source, after + 1, ac);
      if (end === undefined) return undefined;
      const close = checkClose(source, end + 1);
      return close === undefined ? undefined : { urlStart: start + 1, urlEnd: gt, close };
    }
    if (ac === "(") {
      const end = findParenTitleEnd(source, after + 1);
      if (end === undefined) return undefined;
      const close = checkClose(source, end + 1);
      return close === undefined ? undefined : { urlStart: start + 1, urlEnd: gt, close };
    }
    return undefined;
  }

  let pos = start;
  let depth = 0;
  while (pos < source.length) {
    const c = source[pos]!;
    if (c === "\\") {
      if (pos + 1 >= source.length) return undefined;
      pos += 2;
      continue;
    }
    if (c === "(") {
      depth++;
      pos++;
      continue;
    }
    if (c === ")") {
      if (depth === 0) return { urlStart: start, urlEnd: pos, close: pos };
      depth--;
      pos++;
      continue;
    }
    if (c === "\n" || c === "\r") return undefined;
    if (c === " " || c === "\t") {
      const close = validateLinkTail(source, pos);
      return close === undefined ? undefined : { urlStart: start, urlEnd: pos, close };
    }
    if (c < " " && c !== "\t") return undefined;
    pos++;
  }
  return undefined;
}

function linkRanges(source: string, blocked: readonly MarkdownRange[]): MarkdownRange[] {
  const links: MarkdownRange[] = [];
  let bIdx = 0;
  let pos = 0;
  let open = 0;
  while (pos < source.length) {
    bIdx = advanceIdx(blocked, bIdx, pos);
    if (bIdx < blocked.length) {
      const b = blocked[bIdx]!;
      if (pos >= b.start && pos < b.end) {
        if (blankLineInside(source.slice(pos, b.end))) open = 0;
        pos = b.end;
        continue;
      }
    }
    const paragraph = paragraphBreakLen(source, pos);
    if (paragraph > 0) {
      open = 0;
      pos += paragraph;
      continue;
    }
    const c = source[pos]!;
    if (c === "[" && !isEscaped(source, pos)) {
      open++;
      pos++;
      continue;
    }
    if (c === "]" && !isEscaped(source, pos)) {
      if (source[pos + 1] === "(") {
        if (open > 0) {
          const parsed = parseLink(source, pos + 2);
          if (parsed && parsed.urlStart < parsed.urlEnd) {
            links.push({ start: parsed.urlStart, end: parsed.urlEnd });
            pos = parsed.close + 1;
            open--;
            continue;
          }
          open--;
          pos++;
          continue;
        }
        pos++;
        continue;
      }
      if (open > 0) open--;
      pos++;
      continue;
    }
    pos++;
  }
  return links.sort((a, b) => a.start - b.start);
}

function isAlpha(ch: string): boolean {
  return (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z");
}

function isSchemeChar(ch: string): boolean {
  return isAlpha(ch) || (ch >= "0" && ch <= "9") || ch === "+" || ch === "." || ch === "-";
}

// Absolute-URI autolink content: no whitespace, controls or brackets, with a
// valid `scheme:` prefix.
function isAutolinkContent(content: string): boolean {
  if (!content) return false;
  for (const ch of content) {
    if (ch <= " " || ch === "\u007f" || ch === "<" || ch === ">") return false;
  }
  if (!isAlpha(content[0]!)) return false;
  for (let i = 1; i < content.length; i++) {
    const ch = content[i]!;
    if (ch === ":") return true;
    if (!isSchemeChar(ch)) return false;
  }
  return false;
}

// Bare `<absolute-uri>` autolinks; only the inner destination stays literal,
// mirroring inline link destinations.
function autolinkRanges(source: string, blocked: readonly MarkdownRange[]): MarkdownRange[] {
  const ranges: MarkdownRange[] = [];
  let bIdx = 0;
  let pos = 0;
  while (pos < source.length) {
    bIdx = advanceIdx(blocked, bIdx, pos);
    if (bIdx < blocked.length) {
      const b = blocked[bIdx]!;
      if (pos >= b.start && pos < b.end) {
        pos = b.end;
        continue;
      }
    }
    if (source[pos] === "<" && !isEscaped(source, pos)) {
      const gt = findAngleEnd(source, pos + 1);
      if (gt !== undefined && gt > pos + 1 && isAutolinkContent(source.slice(pos + 1, gt))) {
        ranges.push({ start: pos + 1, end: gt });
        pos = gt + 1;
        continue;
      }
    }
    pos++;
  }
  return ranges.sort((a, b) => a.start - b.start);
}

function findByte(line: string, pos: number, byte: string): number | undefined {
  const idx = line.indexOf(byte, pos);
  return idx < 0 ? undefined : idx;
}

function skipLineSpaces(line: string, pos: number): number {
  while (pos < line.length && (line[pos] === " " || line[pos] === "\t" || line[pos] === "\r")) pos++;
  return pos;
}

function isEscapedInLine(line: string, pos: number): boolean {
  let count = 0;
  for (let i = pos - 1; i >= 0 && line[i] === "\\"; i--) count++;
  return count % 2 === 1;
}

function scanBareDest(line: string, start: number): number | undefined {
  let pos = start;
  let depth = 0;
  while (pos < line.length) {
    const c = line[pos]!;
    if (c === "\\") {
      if (pos + 1 >= line.length) return undefined;
      pos += 2;
      continue;
    }
    if (c === " " || c === "\t" || c === "\r") return pos;
    if (c < " ") return undefined;
    if (c === "(") {
      depth++;
      pos++;
      continue;
    }
    if (c === ")") {
      if (depth === 0) return pos;
      depth--;
      pos++;
      continue;
    }
    pos++;
  }
  return pos;
}

function refdefTitleOk(line: string, pos: number): boolean {
  const tail = skipLineSpaces(line, pos);
  if (tail >= line.length) return true;
  const c = line[tail]!;
  if (c === '"' || c === "'") {
    const end = findQuotedEnd(line, tail + 1, c);
    return end !== undefined && skipLineSpaces(line, end + 1) >= line.length;
  }
  if (c === "(") {
    const end = findParenTitleEnd(line, tail + 1);
    return end !== undefined && skipLineSpaces(line, end + 1) >= line.length;
  }
  return false;
}

// Parses a `[label]: destination` line; returns line-relative bracket, URL
// start and URL end offsets.
function parseRefdefLine(line: string): { bracket: number; urlStart: number; urlEnd: number } | undefined {
  const indent = countLeadingSpaces(line);
  if (indent > 3 || indent >= line.length) return undefined;
  if (line[indent] !== "[" || isEscapedInLine(line, indent)) return undefined;
  const close = findByte(line, indent + 1, "]");
  if (close === undefined || close === indent + 1) return undefined;
  if (close + 1 >= line.length || line[close + 1] !== ":") return undefined;
  let pos = skipLineSpaces(line, close + 2);
  if (pos >= line.length) return undefined;
  let urlStart: number;
  let urlEnd: number;
  if (line[pos] === "<") {
    const gt = findByte(line, pos + 1, ">");
    if (gt === undefined) return undefined;
    urlStart = pos + 1;
    urlEnd = gt;
    pos = skipLineSpaces(line, gt + 1);
  } else {
    const end = scanBareDest(line, pos);
    if (end === undefined || end === pos) return undefined;
    urlStart = pos;
    urlEnd = end;
    pos = end;
  }
  if (!refdefTitleOk(line, pos)) return undefined;
  return { bracket: indent, urlStart, urlEnd };
}

// `[label]: destination` lines; only the destination stays literal.
function refdefRanges(source: string, blocked: readonly MarkdownRange[]): MarkdownRange[] {
  const ranges: MarkdownRange[] = [];
  const lines = source.split("\n");
  let offset = 0;
  let bIdx = 0;
  for (const line of lines) {
    const parsed = parseRefdefLine(line);
    if (parsed && parsed.urlStart < parsed.urlEnd) {
      const bracketAbs = offset + parsed.bracket;
      bIdx = advanceIdx(blocked, bIdx, bracketAbs);
      const b = bIdx < blocked.length ? blocked[bIdx]! : undefined;
      if (!b || bracketAbs < b.start || bracketAbs >= b.end) {
        ranges.push({ start: offset + parsed.urlStart, end: offset + parsed.urlEnd });
      }
    }
    offset += line.length + 1;
  }
  return ranges.sort((a, b) => a.start - b.start);
}

/**
 * Parses the prompt once, returning the truncated source plus sorted disjoint
 * literal ranges. Reuse the result for many suppression checks instead of
 * calling `literalRanges` per mention.
 */
export function parseMarkdown(prompt: string): MarkdownDoc {
  const source = truncatePrefix(prompt);
  const fenced = fencedRanges(source);
  const inline = inlineRanges(source, fenced);
  const blocked = mergeSorted(fenced, inline);
  const links = linkRanges(source, blocked);
  const withLinks = mergeSorted(blocked, links);
  const autos = autolinkRanges(source, withLinks);
  const withAutos = mergeSorted(withLinks, autos);
  const refdefs = refdefRanges(source, withAutos);
  return { source, ranges: mergeSorted(withAutos, refdefs) };
}

/**
 * UTF-16 half-open ranges where mention syntax stays literal: fenced code
 * blocks, inline code spans, inline link destinations, inline autolinks
 * (`<https://...>`) and reference-definition URLs (`[label]: https://...`).
 * Bounded to the first 32 KiB of UTF-8 bytes and scanned in linear time.
 *
 * Inline code spans close at the first same-length backtick run (a backslash
 * before the closing run is literal content) and never cross blank lines.
 */
export function literalRanges(prompt: string): MarkdownRange[] {
  return parseMarkdown(prompt).ranges;
}

/**
 * Suppression check against a `parseMarkdown` document or precomputed ranges,
 * without rescanning the prompt for ranges. Escape/email/boundary checks
 * still read `prompt` directly.
 */
export function isSuppressedIn(
  doc: MarkdownDoc | readonly MarkdownRange[],
  prompt: string,
  start: number,
  end: number,
): boolean {
  const ranges: readonly MarkdownRange[] =
    doc !== null && typeof doc === "object" && "ranges" in doc
      ? (doc as MarkdownDoc).ranges
      : (doc as readonly MarkdownRange[]);
  if (!Number.isInteger(start) || !Number.isInteger(end)) return false;
  if (start < 0 || end <= start || end > prompt.length) return false;
  // Lone surrogates would split a character; never suppress those.
  try {
    const slice = prompt.slice(start, end);
    if (/[\uD800-\uDBFF](?![\uDC00-\uDFFF])/.test(slice) || /(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(slice)) {
      return false;
    }
  } catch {
    return false;
  }
  if (isMentionTrigger(prompt, start) && isEscaped(prompt, start)) return true;
  if (prompt[start] === "@" && isEmailLocal(prompt[start - 1])) return true;
  return overlapsSorted(ranges, start, end);
}

/**
 * Whether a `[start, end)` UTF-16 range must not bind: escaped, email
 * context, or any partial overlap with a literal range.
 */
export function isSuppressed(prompt: string, start: number, end: number): boolean {
  if (!Number.isInteger(start) || !Number.isInteger(end)) return false;
  if (start < 0 || end <= start || end > prompt.length) return false;
  // Lone surrogates would split a character; never suppress those.
  try {
    const slice = prompt.slice(start, end);
    if (/[\uD800-\uDBFF](?![\uDC00-\uDFFF])/.test(slice) || /(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(slice)) {
      return false;
    }
  } catch {
    return false;
  }
  if (isMentionTrigger(prompt, start) && isEscaped(prompt, start)) return true;
  if (prompt[start] === "@" && isEmailLocal(prompt[start - 1])) return true;
  return overlapsSorted(parseMarkdown(prompt).ranges, start, end);
}
