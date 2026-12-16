export type Field = { section: string; name: string };
export type Scope = Record<string, string[]>;

export function fieldsFor(rows: Field[]): Scope | null {
  const values = new Map<string, Set<string>>();
  for (const {section, name} of rows) {
    if (!/^[a-zA-Z0-9_-]{1,128}$/.test(section) || !name.trim() || name.includes("\0") || new TextEncoder().encode(name).length > 4096) return null;
    const names = values.get(section) ?? new Set<string>();
    if (names.has(name)) return null;
    values.set(section, names.add(name));
  }
  return values.size ? Object.fromEntries([...values].map(([key, names]) => [key, [...names]])) : null;
}

export function validScope(value: unknown): value is Scope {
  return !!value && typeof value === "object" && !Array.isArray(value) &&
    Object.keys(value).length > 0 && Object.values(value).every(names =>
      Array.isArray(names) && names.length > 0 && names.every(name => typeof name === "string"));
}
