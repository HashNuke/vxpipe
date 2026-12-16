import { Database } from "lucide-react";
import type { VariableUpdate } from "@vxpipe/core";
import { TimelineTimestamp } from "./TimelineTimestamp.js";
import { displayValue, variablePath } from "./Variables.js";

export function variableUpdateLabel(update: VariableUpdate) {
  if (update.source === "api") return "API update";
  return update.decisionCleared ? "Data request decision cleared" : "Data request response";
}

export function VariableUpdateCard({ update, occurredAt, theme, focusRef }: {
  update: VariableUpdate;
  occurredAt: string;
  theme: "light" | "dark";
  focusRef?: (node: HTMLElement | null) => void;
}) {
  const title = variableUpdateLabel(update);
  const fields = Object.entries(update.changes).flatMap(([section, entries]) =>
    entries.map(({ path, value }) => ({ section, path, value })));
  return (
    <article className="vx-variable-update" ref={focusRef} tabIndex={-1} aria-label={title}>
      <header>
        <Database size={15} aria-hidden="true" />
        <strong>{title}</strong>
        {update.source === "data_request" && update.success !== undefined && (
          <span data-success={update.success}>{update.success ? "Successful" : "Unsuccessful"}</span>
        )}
        <TimelineTimestamp occurredAt={occurredAt} theme={theme} />
      </header>
      {fields.length ? (
        <dl>
          {fields.map(({ section, path, value }) => (
            <div key={JSON.stringify([section, ...path])}>
              <dt><span>{variablePath([section])}.</span>{variablePath(path)}</dt>
              <dd>{value === null ? <span className="vx-variable-empty">Cleared</span> : displayValue(value)}</dd>
            </div>
          ))}
        </dl>
      ) : <p>No fields changed</p>}
    </article>
  );
}
