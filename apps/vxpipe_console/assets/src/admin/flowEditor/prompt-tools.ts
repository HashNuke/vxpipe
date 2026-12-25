import { integrationLabel, type ToolCatalog } from "./inspectorTypes";
import { agentModelMode } from "./agent-models";
import type { FlowDefinition, ToolMentionTarget } from "./types";

export type PromptToolOption = { ref: string; label: string; target: ToolMentionTarget };

export function sameToolTarget(a: ToolMentionTarget, b: ToolMentionTarget): boolean {
  if (a.type === "participant_transfer" || b.type === "participant_transfer") return a.type === b.type;
  if (a.type === "mcp" || b.type === "mcp") {
    return a.type === "mcp" && b.type === "mcp" && a.integration === b.integration && a.tool === b.tool;
  }
  return a.type === b.type && a.tool === b.tool;
}

export function promptToolLabel(ref: string, target: ToolMentionTarget, catalog?: ToolCatalog): string {
  if (target.type !== "mcp") return ref;
  const connection = catalog ? integrationLabel(catalog, target.integration) : target.integration;
  return `${connection}.${target.tool}`;
}

/**
 * Pure inventory of mentionable tools for the owning agent: generated
 * transfer first, permission-derived variable actions next, then enabled
 * selections sorted by local alias. MCP labels reuse the catalog display
 * name plus a literal period and the remote tool name.
 *
 * Variable actions mirror CallVariables.Binding.actions exactly: any grant
 * enables read_variables, and only a read+write grant enables the update
 * pair (tool names read_variables, update_variables, update_variable).
 * Platform idle aliases are excluded for speech-to-speech agents, matching
 * AgentProtocol idle profile validation.
 */
export function promptToolOptions(
  flowDefinition: FlowDefinition,
  participantKey: string,
  catalog?: ToolCatalog,
): PromptToolOption[] {
  const participant = flowDefinition.participants[participantKey];
  if (!participant || participant.type !== "agent") return [];
  const options: PromptToolOption[] = [];

  const transfers = Array.isArray(participant.transfers) ? participant.transfers : [];
  if (transfers.length > 0) {
    options.push({ ref: "transfer", label: "transfer", target: { type: "participant_transfer" } });
  }

  const grants = participant.variable_permissions ?? {};
  const values: readonly unknown[] = Object.values(grants);
  // Binding.actions(grants): read when map_size(grants) > 0, write when any grant is read_write.
  const hasRead = Object.keys(grants).length > 0;
  const hasWrite = values.some(
    (grant) => Array.isArray(grant) && (grant as readonly string[]).includes("read") && (grant as readonly string[]).includes("write"),
  );
  if (hasRead) {
    options.push({ ref: "read_variables", label: "read_variables", target: { type: "call_variable", tool: "read_variables" } });
  }
  if (hasWrite) {
    options.push({ ref: "update_variables", label: "update_variables", target: { type: "call_variable", tool: "update_variables" } });
    options.push({ ref: "update_variable", label: "update_variable", target: { type: "call_variable", tool: "update_variable" } });
  }

  const configured = participant.tools ?? {};
  const speech = agentModelMode(flowDefinition, participantKey) === "speech_to_speech";
  for (const [ref, selection] of Object.entries(configured).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))) {
    if (!selection || typeof selection !== "object") continue;
    if (selection.type === "host" || selection.type === "platform") {
      if (typeof selection.tool !== "string" || !selection.tool) continue;
      if (speech && selection.type === "platform" && selection.tool === "idle") continue;
      options.push({ ref, label: ref, target: { type: selection.type, tool: selection.tool } });
    } else if (selection.type === "mcp") {
      if (typeof selection.tool !== "string" || !selection.tool) continue;
      if (typeof selection.integration !== "string" || !selection.integration) continue;
      const target = { type: "mcp" as const, integration: selection.integration, tool: selection.tool };
      options.push({ ref, label: promptToolLabel(ref, target, catalog), target });
    }
  }
  return options;
}
