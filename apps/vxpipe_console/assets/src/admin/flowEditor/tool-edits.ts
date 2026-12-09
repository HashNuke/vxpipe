import { editSource, requireIdentifier } from "./editSource";
import { agent } from "./edits";
import { repointToolMentions } from "./prompt-mentions";
import type { SourceDocument, ToolMentionTarget, ToolSelection } from "./types";

const reservedNames = new Set(["transfer", "read_variables", "update_variables", "update_variable"]);
export const toolIdentity = (tool: Pick<ToolSelection, "type" | "tool" | "integration">) => JSON.stringify([tool.type, tool.integration ?? "", tool.tool]);
type CatalogSelection = ToolSelection & { registered_name?: string };
export const registeredToolName = (tool: CatalogSelection) => tool.type === "mcp" ? tool.registered_name ?? `${tool.integration}__${tool.tool}` : tool.tool;

export function registeredToolNameIssue(name: string): string | undefined {
  if (name.length > 64) return "Name exceeds 64 characters";
  if (!/^[A-Za-z_][A-Za-z0-9_]*(-[A-Za-z0-9_]+)*$/.test(name)) return "Unsupported name format";
}

// Build the whole change before publishing it so a failed addition never leaves a partial batch.
export function addTools(document: SourceDocument, participantKey: string, selections: CatalogSelection[]): SourceDocument {
  const unique = [...new Map(selections.map((selection) => [toolIdentity(selection), selection])).values()];
  return unique.reduce((draft, { registered_name, ...selection }) => {
    const name = registeredToolName({ ...selection, registered_name });
    return setTool(draft, participantKey, undefined, name, selection);
  }, document);
}

export function setTool(document: SourceDocument, participantKey: string, previous: string | undefined, name: string, selection: ToolSelection): SourceDocument {
  return editSource(document, (source) => {
    if (selection.type === "mcp" && name !== previous) {
      const issue = registeredToolNameIssue(name);
      if (issue) throw new Error(issue);
    }
    requireIdentifier(name);
    requireIdentifier(selection.tool);
    if (reservedNames.has(name)) throw new Error("That key is reserved for a platform tool.");
    if (reservedNames.has(previous ?? "")) throw new Error("That key is reserved for a platform tool.");
    if (selection.type === "host" && name !== selection.tool) throw new Error("Host tools must use their registered name as the local key.");
    if (selection.type === "mcp") requireIdentifier(selection.integration ?? "");
    const target = agent(source, participantKey);
    const tools = target.tools ?? {};
    if (previous !== undefined && !Object.hasOwn(tools, previous)) throw new Error("That tool no longer exists.");
    if (previous !== name && Object.hasOwn(tools, name)) throw new Error("That tool key already exists.");
    const previousSelection = previous !== undefined ? (tools[previous] as ToolSelection | undefined) : undefined;
    target.tools = previous === name ? { ...tools, [name]: structuredClone(selection) } : Object.fromEntries([
      ...Object.entries(tools).filter(([key]) => key !== previous),
      [name, structuredClone(selection)],
    ]);
    const overrides = source.tool_visibility_overrides;
    const visibility = overrides && Object.hasOwn(overrides, participantKey) ? overrides[participantKey] : undefined;
    if (previous !== undefined && previous !== name && visibility && Object.hasOwn(visibility, previous)) {
      overrides![participantKey] = Object.fromEntries(Object.entries(visibility).filter(([key]) => key !== name).map(([key, value]) => [key === previous ? name : key, value]));
    }
    if (previous !== undefined && previous !== name && target.prompt_mentions?.length && target.prompt) {
      const oldTarget = previousSelection ? selectionToTarget(previousSelection) : undefined;
      const newTarget = selectionToTarget(selection);
      // Changing target identity leaves occurrences stale for explicit repair;
      // only a pure alias rename (same identity) rewrites bound occurrences.
      // Key order in stored JSON never changes semantics.
      if (oldTarget && newTarget && !targetsEqual(oldTarget, newTarget)) return;
      const hasMatch = target.prompt_mentions.some(
        (mention) => mention.kind === "tool" && mention.tool_ref === previous &&
          (oldTarget === undefined || targetsEqual(mention.target, oldTarget)),
      );
      // Preserve source byte snapshots when no bound occurrence matches.
      if (!hasMatch) return;
      const rewritten = repointToolMentions(target.prompt, target.prompt_mentions,
        (mention) => mention.kind === "tool" && mention.tool_ref === previous &&
          (oldTarget === undefined || targetsEqual(mention.target, oldTarget)),
        { tool_ref: name, target: newTarget });
      target.prompt = rewritten.prompt;
      target.prompt_mentions = rewritten.mentions;
    }
  });
}

function selectionToTarget(selection: ToolSelection): ToolMentionTarget {
  if (selection.type === "mcp") return { type: "mcp", integration: selection.integration!, tool: selection.tool };
  return { type: selection.type, tool: selection.tool } as ToolMentionTarget;
}

function targetsEqual(a: ToolMentionTarget, b: ToolMentionTarget): boolean {
  if (a.type !== b.type) return false;
  switch (a.type) {
    case "participant_transfer": return true;
    case "call_variable": return a.tool === (b as { tool: string }).tool;
    case "host":
    case "platform": return a.tool === (b as { tool: string }).tool;
    case "mcp": {
      const other = b as { integration: string; tool: string };
      return a.integration === other.integration && a.tool === other.tool;
    }
  }
}
