import { keypadKeys, transferIssue, variableIssue } from "./keypad-actions";
import { transferAllowlist } from "./participant-fields";
import { Fields, type ObjectValue } from "./validationFields";

export function validateKeypad(fields: Fields, source: ObjectValue, participants: ObjectValue, owner: string, item: ObjectValue) {
  const rows = item.keypad_actions;
  if (rows === undefined) return;
  const path = ["participants", owner, "keypad_actions"];
  if (!Array.isArray(rows)) { fields.issue(path, "must be an array"); return; }
  const allowlist = transferAllowlist(item);
  const seen = new Set<string>();
  rows.forEach((value, index) => {
    const rowPath = [...path, String(index)];
    const row = fields.object(value, rowPath);
    const targets = row.type === "transfer" ? ["participant"] : ["section", "path"];
    fields.object(row, rowPath, ["key", "pressed_by", "type", ...targets]);
    fields.enumeration(row.key, [...rowPath, "key"], keypadKeys);
    fields.enumeration(row.pressed_by, [...rowPath, "pressed_by"], item.type === "human" ? ["caller", owner] : ["caller"]);
    if (typeof row.key === "string" && typeof row.pressed_by === "string") {
      const pair = JSON.stringify([row.pressed_by, row.key]);
      if (seen.has(pair)) fields.issue([...rowPath, "key"], "must be unique for this presser");
      seen.add(pair);
    }
    fields.enumeration(row.type, [...rowPath, "type"], item.type === "human" ? ["transfer"] : ["transfer", "variable"]);
    if (row.type === "transfer") {
      const target = row.participant;
      const location = [...rowPath, "participant"];
      if (!fields.identifier(target, location)) return;
      const reason = transferIssue(participants, owner, target, allowlist);
      if (reason) fields.issue(location, reason);
    } else if (row.type === "variable" && item.type === "agent" && fields.identifier(row.section, [...rowPath, "section"])) {
      const issue = variableIssue(source.call_variables, item, row.section, row.path);
      if (issue) fields.issue([...rowPath, issue.field], issue.reason);
    }
  });
}
