import { Link2 } from "lucide-react";
import type { JsonValue, VariableSection, VariableSetter, VariableSnapshot } from "@vxpipe/core";

export function variablePath(path: readonly string[]) {
  return path.map(name => name.includes(".") ? `“${name}”` : name).join(".");
}

export function displayValue(value: JsonValue) {
  if (value === null) return <span className="vx-variable-empty">null</span>;
  if (typeof value === "boolean") return value ? "true" : "false";
  if (typeof value === "string" || typeof value === "number")
    return String(value);
  return <pre>{JSON.stringify(value, null, 2)}</pre>;
}

function propertyValue(value: JsonValue, path: readonly string[]): JsonValue | undefined {
  let current: JsonValue | undefined = value;
  for (const key of path) {
    if (current === null || typeof current !== "object" || Array.isArray(current)) return undefined;
    current = (current as Readonly<Record<string, JsonValue>>)[key];
  }
  return current;
}

function properties(section: VariableSection) {
  if (section.properties) return section.properties.map(({path, lastSetter}) => ({
    path, lastSetter, value: propertyValue(section.value, path),
  }));
  const value = section.value;
  const entries = value !== null && typeof value === "object" && !Array.isArray(value)
    ? Object.entries(value) : [["value", value] as const];
  return entries.map(([name, value]) => ({path: [name], value, lastSetter: undefined}));
}

export function Variables({ snapshot, resolveSetter }: {
  snapshot: VariableSnapshot | null;
  resolveSetter: (setter: VariableSetter, section: string, path: readonly string[]) => { label: string; show: () => void } | undefined;
}) {
  if (!snapshot)
    return (
      <section className="vx-variables vx-empty" aria-label="Call variables">
        <h2>Variables unavailable</h2>
      </section>
    );

  const sections = Object.entries(snapshot.sections);
  return (
    <section className="vx-variables" aria-label="Call variables">
      {sections.length === 0 ? (
        <div className="vx-empty">
          <h2>No variables</h2>
        </div>
      ) : (
        <div className="vx-variable-sections">
          {sections.map(([name, section]) => (
            <article className="vx-variable-section" key={name}>
              <header>
                <h2>{name}</h2>
              </header>
              <dl>
                {properties(section).map(({ path, value, lastSetter }) => {
                  const target = lastSetter && resolveSetter(lastSetter, name, path);
                  const label = target ? `Show where this was set: ${target.label}`
                    : lastSetter === null ? "Not set during this call" : "Source unavailable";
                  return (
                    <div key={JSON.stringify(path)}>
                      <dt>
                        <span className="vx-variable-link" title={label}>
                          <button type="button" aria-label={label} disabled={!target} onClick={target?.show}>
                            <Link2 size={12} aria-hidden="true" />
                          </button>
                        </span>
                        <span>{variablePath(path)}</span>
                      </dt>
                      <dd>{value === undefined ? <span className="vx-variable-empty">Not set</span> : displayValue(value)}</dd>
                    </div>
                  );
                })}
              </dl>
            </article>
          ))}
        </div>
      )}
    </section>
  );
}
