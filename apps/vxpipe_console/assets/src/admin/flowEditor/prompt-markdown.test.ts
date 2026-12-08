import { expect, test } from "vitest";
import { isSuppressed, isSuppressedIn, literalRanges, parseMarkdown } from "./prompt-markdown";
import fixture from "../../../../../vxpipe_call_engine/priv/prompt_markdown_cases.json";

type FixtureCase = {
  name: string;
  prompt: string;
  literals: Array<[number, number]>;
  probes: Array<{ start: number; end: number; suppressed: boolean; note: string }>;
};

const cases = (fixture as { cases: FixtureCase[] }).cases;

test("shared fixture literal ranges match across languages", () => {
  for (const c of cases) {
    expect(literalRanges(c.prompt)).toEqual(
      c.literals.map(([start, end]) => ({ start, end })),
    );
  }
});

test("shared fixture suppression probes match across languages", () => {
  for (const c of cases) {
    for (const probe of c.probes) {
      expect(isSuppressed(c.prompt, probe.start, probe.end)).toBe(probe.suppressed);
    }
  }
});

test("UTF-16 indices stay exact with emoji before literals", () => {
  // "🙂" is one code point but two UTF-16 units; " " is one.
  const prompt = "🙂 `code` 🙂";
  expect(literalRanges(prompt)).toEqual([{ start: 3, end: 9 }]);
  expect(isSuppressed(prompt, 4, 8)).toBe(true);
  expect(isSuppressed(prompt, 0, 2)).toBe(false);
});

test("invalid ranges are never suppressed", () => {
  const prompt = "Use `code` here.";
  expect(isSuppressed(prompt, 5, 5)).toBe(false);
  expect(isSuppressed(prompt, 9, 5)).toBe(false);
  expect(isSuppressed(prompt, -1, 5)).toBe(false);
  expect(isSuppressed(prompt, 0, prompt.length + 10)).toBe(false);
});

test("scanning is bounded to 32 KiB", () => {
  const prefix = "a".repeat(32_768);
  const prompt = `${prefix}\n\`\`\`\ncode\n\`\`\`\n`;
  // Fence entirely after the byte budget must be ignored.
  // ASCII so UTF-16 length equals byte length for this prefix.
  expect(literalRanges(prompt)).toEqual([]);

  const inner = `\`\`\`\ncode\n\`\`\`\n${"b".repeat(32_768)}`;
  expect(literalRanges(inner)).toEqual([{ start: 0, end: 12 }]);
});

test("32 KiB of short code spans scans without per-character range rescans", () => {
  const prompt = "`a` ".repeat(32_768 / 4);
  expect(prompt.length).toBe(32_768);
  const ranges = literalRanges(prompt);
  expect(ranges).toHaveLength(8192);
  expect(ranges[0]).toEqual({ start: 0, end: 3 });
  expect(isSuppressed(prompt, 1, 2)).toBe(true);
  expect(isSuppressed(prompt, 3, 4)).toBe(false);
});

test("parse-once document agrees with per-call suppression", () => {
  for (const c of cases) {
    const doc = parseMarkdown(c.prompt);
    expect(doc.ranges).toEqual(c.literals.map(([start, end]) => ({ start, end })));
    for (const probe of c.probes) {
      expect(isSuppressedIn(doc, c.prompt, probe.start, probe.end)).toBe(probe.suppressed);
      expect(isSuppressedIn(doc.ranges, c.prompt, probe.start, probe.end)).toBe(probe.suppressed);
    }
  }
});
