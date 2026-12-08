import { parseSourceJson, parseSourceNumber, stringifySourceJson } from "./source-json";
import type { FlowSource, SourceDocument } from "./types";

export function parseSource(json: string): SourceDocument {
  let hasIntegerValuedFloat = false;
  const source = parseSourceJson(json, (token) => {
    const value = parseSourceNumber(token);
    if (Number.isInteger(value) && /[.eE]/.test(token)) hasIntegerValuedFloat = true;
    return value;
  });
  if (!record(source) || !record(source.participants)) {
    throw new Error("The flow must be an object with participants.");
  }
  // JSON floats like 3.0 or 9007199254740991.1 can become integer-valued JS numbers.
  if (hasIntegerValuedFloat && Number.isInteger(source.participant_key_sequence)) {
    const tokens = parseSourceJson(json, (token) => token);
    if (record(tokens) && /[.eE]/.test(String(tokens.participant_key_sequence))) {
      throw new Error("participant_key_sequence must be a JSON integer.");
    }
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
