import { keypadKeys, keypadRows, transferIssue, variableIssue } from "./keypad-actions";
import { keypadPressers, transferAllowlist } from "./participant-fields";
import { Fields, type ObjectValue } from "./validationFields";

export function validateKeypad(fields: Fields, flowDefinition: ObjectValue, participants: ObjectValue, owner: string, item: ObjectValue) {
  const rows = item.keypad_actions;
  if (rows === undefined) return;
  const path = ["participants", owner, "keypad_actions"];
  const groups = fields.object(rows, path);
  for (const [presser, group] of Object.entries(groups)) {
    const location = [...path, presser];
    if (!keypadPressers(item.type).some(name => name === presser)) {
      fields.issue(location, presser === "self" ? "Only human agents can press their own keys." : "Presser must be caller or self.");
    }
    fields.object(group, location);
  }
  const allowlist = transferAllowlist(item);
  keypadRows(groups).forEach(({ pressed_by, key, value }) => {
    const rowPath = [...path, pressed_by, key];
    fields.enumeration(key, rowPath, keypadKeys);
    const row = fields.object(value, rowPath);
    const targets = row.type === "transfer" ? ["participant"] : ["section", "path"];
    fields.object(row, rowPath, ["type", ...targets]);
    fields.enumeration(row.type, [...rowPath, "type"], item.type === "agent" ? ["transfer", "variable"] : ["transfer"]);
    if (row.type === "transfer") {
      const target = row.participant;
      const location = [...rowPath, "participant"];
      if (!fields.identifier(target, location)) return;
      const reason = transferIssue(participants, owner, target, allowlist);
      if (reason) fields.issue(location, reason);
    } else if (row.type === "variable" && item.type === "agent" && fields.identifier(row.section, [...rowPath, "section"])) {
      const issue = variableIssue(flowDefinition.call_variables, item, row.section, row.path);
      if (issue) fields.issue([...rowPath, issue.field], issue.reason);
    }
  });
}
