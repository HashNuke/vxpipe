import type { SourceIssue } from "./types";

/** One draft-issue classification for form Save, JSON Apply and header availability. */
export const DRAFT_ISSUE_CODES = [
  "missing_model_selection",
  "caller_id_required",
  "caller_id_invalid",
  "caller_id_incoming_unavailable",
  "caller_id_not_in_inventory",
] as const;
export type DraftIssueCode = (typeof DRAFT_ISSUE_CODES)[number];

/** Inventory findings stay retryable: Publish is allowed to re-check them. */
export const INVENTORY_RETRYABLE_CODES = ["caller_id_not_in_inventory"] as const;

const draftCodes = new Set<string>(DRAFT_ISSUE_CODES);
const inventoryCodes = new Set<string>(INVENTORY_RETRYABLE_CODES);

export function isDraftIssueCode(code: string): boolean {
  return draftCodes.has(code);
}

export function isInventoryRetryableCode(code: string): boolean {
  return inventoryCodes.has(code);
}

export function isPublishBlockingIssue(issue: Pick<SourceIssue, "code">): boolean {
  return !isInventoryRetryableCode(issue.code);
}

export function isSaveBlockingIssue(issue: Pick<SourceIssue, "code">): boolean {
  return !isDraftIssueCode(issue.code);
}

export function saveBlockingIssues(issues: SourceIssue[]): SourceIssue[] {
  return issues.filter(isSaveBlockingIssue);
}

export function publishBlockingIssues(issues: SourceIssue[]): SourceIssue[] {
  return issues.filter(isPublishBlockingIssue);
}
