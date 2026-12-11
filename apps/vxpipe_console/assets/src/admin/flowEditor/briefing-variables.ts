import { record } from "./validationFields";
import type { VariableOption } from "./prompt-editor";

/** Liquid selectors keep a property named "first.name" distinct from two nested fields. */
export function briefingVariables(variables: unknown): VariableOption[] {
  const options: VariableOption[] = [];
  function visit(section: string, prefix: string, schema: unknown) {
    if (!record(schema) || !record(schema.properties)) return;
    for (const [key, child] of Object.entries(schema.properties)) {
      const selector = /^[\w-]+$/.test(key) ? "." + key : "[" + JSON.stringify(key) + "]";
      const expression = prefix + selector;
      options.push({ section, field: expression.slice(section.length), expression });
      visit(section, expression, child);
    }
  }
  if (record(variables) && record(variables.sections)) {
    for (const [section, definition] of Object.entries(variables.sections)) {
      if (record(definition)) visit(section, section, definition.schema);
    }
  }
  return options;
}

/** Check simple interpolations locally. Solid owns tag scopes, filters and complex selectors. */
export function briefingIssue(text: string, variables: unknown) {
  if (!text.includes("{{") && !text.includes("{%")) return;
  if (text.includes("{%")) {
    if (!text.includes("{{") && !text.includes("%}")) return "must be a valid Liquid briefing template";
    if (/^\s*{%-?\s*render\b[^%]*-?%}\s*$/.test(text)) return "must not render other templates";
    return;
  }
  const declared = new Set(briefingVariables(variables).map(option => option.expression));
  for (const match of text.matchAll(/{{-?([\s\S]*?)(?:-?}}|$)/g)) {
    if (!match[0].endsWith("}}") || !match[1]?.trim()) return "must be a valid Liquid briefing template";
    const path = /^\s*([A-Za-z_][\w-]*(?:\.[\w-]+)*)\s*(?:\||$)/.exec(match[1])?.[1];
    // Liquid also exposes collection accessors. Solid checks these against the schema.
    if (path && !["nil", "true", "false", "empty", "blank"].includes(path) && !declared.has(path) && !/\.(?:size|first|last)(?:\.|$)/.test(path)) {
      return "must use declared variable paths and standard Liquid filters";
    }
  }
}
