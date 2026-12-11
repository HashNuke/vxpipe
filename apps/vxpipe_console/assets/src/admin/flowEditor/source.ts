import { parseSourceJson, parseSourceNumber, stringifySourceJson } from "./source-json";
import type { FlowSource, SourceDocument } from "./types";

/** Preserve the integer-token contract even when a JSON float rounds to a JS integer. */
export function parsePortableJson(json: string, scope: "participant" | "flow"): unknown {
  let hasIntegerValuedFloat = false;
  let source: unknown;
  try {
    source = parseSourceJson(json, (token) => {
      const value = parseSourceNumber(token);
      if (Number.isInteger(value) && /[.eE]/.test(token)) hasIntegerValuedFloat = true;
      return value;
    });
  } catch {
    throw new Error("Enter valid JSON before applying changes.");
  }
  if (!hasIntegerValuedFloat) return source;

  const float = Symbol("JSON float");
  const tokens = parseSourceJson(json, (token) => /[.eE]/.test(token) ? float : token);
  if (!record(tokens)) return source;
  if (scope === "flow" && tokens.participant_key_sequence === float) {
    throw new Error("participant_key_sequence must be a JSON integer.");
  }
  const participants = scope === "participant" ? [tokens] : record(tokens.participants) ? Object.values(tokens.participants) : [];
  for (const participant of participants) {
    if (!record(participant)) continue;
    if (participant.type === "entry" && participant.wait_for_key_ms === float) {
      throw new Error("wait_for_key_ms must be a JSON integer.");
    }
    if (!Array.isArray(participant.prompt_mentions)) continue;
    for (const [index, mention] of participant.prompt_mentions.entries()) {
      if (!record(mention)) continue;
      for (const offset of ["start", "end"]) {
        if (mention[offset] === float) throw new Error(`prompt_mentions.${index}.${offset} must be a JSON integer.`);
      }
    }
  }
  return source;
}

export function parseSource(json: string): SourceDocument {
  const source = parsePortableJson(json, "flow");
  if (!record(source) || !record(source.participants)) {
    throw new Error("The flow must be an object with participants.");
  }
  if (source.schema_version !== "20261128.01" && source.schema_version !== "20261125.01" && source.schema_version !== "20261004.01" && source.schema_version !== "20260915.01") {
    throw new Error("This flow schema version is not supported by the editor.");
  }
  const readOnly = source.schema_version !== "20261128.01" && source.schema_version !== "20261125.01";
  return {
    source: source as FlowSource,
    readOnly,
    ...(readOnly ? { notice: `Schema ${source.schema_version} opens read-only. Its source is preserved.` } : {}),
  };
}

export function serializeSource(document: SourceDocument): string {
  return stringifySourceJson(document.source, 2)!;
}

function record(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
