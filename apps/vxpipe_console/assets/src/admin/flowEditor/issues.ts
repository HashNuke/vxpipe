import { stringifySourceJson } from "./source-json";
import { isDraftIssueCode } from "./draft-issues";
import { actionOutcome, locateIssue, type ActionResult } from "./errorPresentation";
import type { FlowDefinition, SourceIssue } from "./types";

export function mergeIssues(client: SourceIssue[], backend?: SourceIssue): SourceIssue[] {
  if (!backend) return client;
  if (!client.some((issue) => sameIssue(issue, backend))) return [...client, backend];
  let replaced = false;
  const next: SourceIssue[] = [];
  for (const issue of client) {
    if (sameIssue(issue, backend)) {
      if (!replaced) {
        next.push(backend);
        replaced = true;
      }
    } else {
      next.push(issue);
    }
  }
  return next;
}
export function issueCounts(flowDefinition: FlowDefinition, issues: SourceIssue[]) {
  const nodes = new Map<string, number>();
  const tabs = new Map<string, Map<string, number>>();
  for (const issue of issues) {
    const location = locateIssue(flowDefinition, issue.path);
    if (!location) continue;
    nodes.set(location.nodeId, (nodes.get(location.nodeId) ?? 0) + 1);
    const entryConnection = location.nodeId === "$settings" && location.tab === "connection";
    if (entryConnection || location.nodeId === "$source") nodes.set("$entry", (nodes.get("$entry") ?? 0) + 1);
    const counts = tabs.get(location.nodeId) ?? new Map<string, number>();
    counts.set(location.tab, (counts.get(location.tab) ?? 0) + 1);
    tabs.set(location.nodeId, counts);
  }
  return { nodes: Object.fromEntries(nodes), tabs: Object.fromEntries([...tabs].map(([node, counts]) => [node, Object.fromEntries(counts)])) };
}
const fieldCodes = new Set(["invalid_flow", "unsupported_call_plan", "flow_not_publishable", "missing_model_selection", "provider_credential_unavailable", "provider_service_forbidden", "telephony_caller_id_missing", "invalid_telephony_route", "private_flow_material", "caller_id_required", "caller_id_invalid", "caller_id_incoming_unavailable", "caller_id_not_in_inventory"]);
const draftIssueCodes = { has: (code: string) => isDraftIssueCode(code) };
const singletonDraftCodes = new Set<string>([]);
function samePath(a: string[], b: string[]): boolean {
  return JSON.stringify(a) === JSON.stringify(b);
}
function sameIssue(a: { code: string; path: string[]; reason: string }, b: { code: string; path: string[]; reason: string }): boolean {
  if (a.code !== b.code || !samePath(a.path, b.path)) return false;
  if (singletonDraftCodes.has(a.code)) return true;
  return a.reason === b.reason;
}
export function backendIssue(flowDefinition: FlowDefinition, result: ActionResult): SourceIssue | undefined {
  const error = result.error;
  if (result.status === 401 || !error || !fieldCodes.has(error.code)) return undefined;
  return { code: error.code, path: error.path ?? [], reason: error.code === "private_flow_material" ? actionOutcome(flowDefinition, "save", result).message : error.reason || actionOutcome(flowDefinition, "save", result).message };
}
export function backendIssues(flowDefinition: FlowDefinition, result: ActionResult): SourceIssue[] {
  const listed = result.error?.validationErrors ?? result.validationErrors;
  if (listed?.length) {
    return listed.flatMap((issue) => {
      if (!issue || typeof issue.code !== "string" || !fieldCodes.has(issue.code)) return [];
      const path = Array.isArray(issue.path) && issue.path.every((part) => typeof part === "string") ? issue.path : [];
      const reason = issue.code === "private_flow_material"
        ? actionOutcome(flowDefinition, "save", result).message
        : typeof issue.reason === "string" && issue.reason ? issue.reason : actionOutcome(flowDefinition, "save", { ...result, error: { ...issue, path } }).message;
      return [{ code: issue.code, path, reason }];
    });
  }
  const single = backendIssue(flowDefinition, result);
  return single ? [single] : [];
}
export function mergeBackendIssues(client: SourceIssue[], backends: SourceIssue[]): SourceIssue[] {
  const backendList: SourceIssue[] = [];
  for (const backend of backends) {
    if (!backendList.some((issue) => sameIssue(issue, backend))) backendList.push(backend);
  }
  const merged = client.filter((issue) =>
    !draftIssueCodes.has(issue.code) || !backendList.some((backend) => sameIssue(backend, issue)));
  for (const backend of backendList) {
    if (!merged.some((issue) => sameIssue(issue, backend))) merged.push(backend);
  }
  return merged;
}
export function retainBackendIssue(issue: SourceIssue | undefined, previous: FlowDefinition, next: FlowDefinition, nextClientIssues?: SourceIssue[]): SourceIssue | undefined {
  if (!issue) return undefined;
  if (draftIssueCodes.has(issue.code) && nextClientIssues !== undefined) {
    return nextClientIssues.some((client) => sameIssue(client, issue)) ? issue : undefined;
  }
  return stringifySourceJson(pathValue(previous, issue.path)) === stringifySourceJson(pathValue(next, issue.path)) ? issue : undefined;
}
function pathValue(flowDefinition: FlowDefinition, path: string[]): unknown {
  let value: unknown = flowDefinition;
  for (const part of path) {
    if (value === null || typeof value !== "object" || !Object.hasOwn(value, part)) return undefined;
    value = (value as Record<string, unknown>)[part];
  }
  return value;
}
