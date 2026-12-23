import type { Edge, Node } from "@xyflow/react";
import { projectGraph } from "./graph";
import { effectiveParticipantName } from "./participant-names";
import { isTransferDestination } from "./participants";
import type { SourceDocument } from "./types";

// Callpipe card geometry; source graph order replaces its mutable Dagre graph.
export const FLOW_NODE_WIDTH = 320;
export const FLOW_LAYOUT_NODE_SEPARATION = 80;
export const FLOW_LAYOUT_MARGIN = 48;
export type FlowNodeData = {
  kind: "entry" | "agent" | "human";
  label: string;
  subtitle: string;
  route?: { primary: string; fallback: string };
  toolCount: number;
  variableCount: number;
  issueCount: number;
  readOnly: boolean;
};
export type CanvasNode = Node<FlowNodeData, "flowNode">;

export function canvasGraph(document: SourceDocument, selectedNodeId: string | null = null, issues: Record<string, number> = {}): { nodes: CanvasNode[]; edges: Edge[] } {
  const graph = projectGraph(document);
  const entryKey = graph.nodes[0]?.participantKey ?? "";
  const entryName = entryKey ? effectiveParticipantName(document.source, entryKey) : "Entry";
  return {
    nodes: graph.nodes.map((node) => {
      const participant = document.source.participants[node.participantKey];
      const agent = participant?.type === "agent" ? participant : undefined;
      return {
        id: node.id,
        type: "flowNode",
        position: {
          x: FLOW_LAYOUT_MARGIN + (node.position.y / 180) * (FLOW_NODE_WIDTH + FLOW_LAYOUT_NODE_SEPARATION),
          y: FLOW_LAYOUT_MARGIN + (node.position.x / 320) * 220,
        },
        selected: selectedNodeId === node.id,
        deletable: false,
        data: {
          kind: node.kind,
          label: node.kind === "entry" ? "Entry" : effectiveParticipantName(document.source, node.participantKey),
          subtitle: node.kind === "entry" ? `${document.source.outgoing_call ? "Outgoing" : "Incoming"} · ${effectiveParticipantName(document.source, node.participantKey)}` : "",
          toolCount: Object.keys(agent?.tools ?? {}).length + (agent?.transfers?.length ? 1 : 0),
          variableCount: Object.entries(agent?.variable_permissions ?? {}).reduce((count, [key, permissions]) => {
            const sections = document.source.call_variables?.sections;
            const section = sections && Object.hasOwn(sections, key) ? sections[key] : undefined;
            return count + (permissions.some((permission) => permission === "write") ? Object.keys(section?.schema.properties ?? {}).length : 0);
          }, 0),
          issueCount: issues[node.id] ?? 0,
          readOnly: document.readOnly,
        },
      };
    }),
    edges: graph.edges.map((edge) => {
      const sourceName = edge.source === "$entry" ? "Entry" : effectiveParticipantName(document.source, edge.source);
      const targetName = edge.target === "$entry" ? entryName : effectiveParticipantName(document.source, edge.target);
      const accessible = edge.locked ? `Entry to ${targetName}` : `Transfer from ${sourceName} to ${targetName}`;
      const direction = edge.source === selectedNodeId ? "outgoing" : edge.target === selectedNodeId ? "incoming" : null;
      return {
        ...edge, type: "smoothstep", deletable: false, reconnectable: false, ariaLabel: accessible,
        label: edge.locked ? undefined : direction ?? "transfer",
        zIndex: direction ? 1 : 0,
        style: direction ? { stroke: "var(--primary)", strokeWidth: 3 } : { stroke: "var(--muted-foreground)" },
        labelStyle: direction ? { fill: "var(--primary)", fontWeight: 600 } : { fill: "var(--foreground)" },
        labelBgStyle: { fill: "var(--background)" },
      };
    }),
  };
}

export function canConnectParticipants(document: SourceDocument, source: string, target: string): boolean {
  const targetKey = target === "$entry" ? projectGraph(document).nodes[0]!.participantKey : target;
  return !document.readOnly && target !== "$entry" && source !== targetKey && document.source.participants[source]?.type === "agent" && isTransferDestination(document.source, targetKey);
}

export const flowFitViewOptions = { padding: 0.3, maxZoom: 0.85 };
