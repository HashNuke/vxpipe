import { parse, stringify } from "lossless-json";

/** Large JSON integers use bigint internally; the wire format remains JSON numbers. */
export function parseSourceNumber(text: string): number | bigint {
  const number = Number(text);
  return /^-?\d+$/.test(text) && !Number.isSafeInteger(number) ? BigInt(text) : number;
}

export function parseSourceJson(text: string, parseNumber: (token: string) => unknown = parseSourceNumber): unknown {
  const options = { parseNumber };
  if (!text.includes("__proto__") && !text.includes("\\u")) return parse(text, undefined, options);

  // Lossless JSON assigns object properties to a plain object. Shield the one
  // setter key, and escape any existing marker keys to keep the mapping unique.
  const escaped = text.replace(/"(?:[^"\\]|\\.)*"(\s*:)?/gs, (token, separator: string | undefined) => {
    if (!separator) return token;
    const key: string = JSON.parse(token.slice(0, -separator.length));
    return key === "__proto__" || key.startsWith("\0") ? JSON.stringify("\0" + key) + separator : token;
  });
  if (escaped === text) return parse(text, undefined, options);

  return parse(escaped, (_, value: unknown) => {
    if (!value || typeof value !== "object" || Array.isArray(value)) return value;
    const entries = Object.entries(value);
    if (!entries.some(([key]) => key.startsWith("\0"))) return value;
    return Object.fromEntries(entries.map(([key, item]) => [key.startsWith("\0") ? key.slice(1) : key, item]));
  }, options);
}

export function stringifySourceJson(value: unknown, space?: number): string | undefined {
  return stringify(value, undefined, space);
}
