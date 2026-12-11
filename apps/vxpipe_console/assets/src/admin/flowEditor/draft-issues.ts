import type { SourceIssue } from "./types";

/** One draft-issue classification for form Save, JSON Apply and header availability. */
export const DRAFT_ISSUE_CODES = ["missing_model_selection", "opening_model_conflict"] as const;
export type DraftIssueCode = (typeof DRAFT_ISSUE_CODES)[number];

const draftCodes = new Set<string>(DRAFT_ISSUE_CODES);

export function isDraftIssueCode(code: string): boolean {
  return draftCodes.has(code);
}

export function isSaveBlockingIssue(issue: Pick<SourceIssue, "code">): boolean {
  return !isDraftIssueCode(issue.code);
}

export function saveBlockingIssues(issues: SourceIssue[]): SourceIssue[] {
  return issues.filter(isSaveBlockingIssue);
}
