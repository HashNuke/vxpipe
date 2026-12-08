export const TENANT_NAME_MIN_LENGTH = 3;
export const TENANT_NAME_MAX_LENGTH = 256;

export function tenantNameLength(value: string): number {
  const trimmed = value.trim();
  const segmenter = new Intl.Segmenter(undefined, { granularity: "grapheme" });
  return [...segmenter.segment(trimmed)].length;
}

export function validateTenantName(value: string): string | undefined {
  const length = tenantNameLength(value);
  if (length < TENANT_NAME_MIN_LENGTH) {
    return "Tenant name must be at least 3 characters.";
  }
  if (length > TENANT_NAME_MAX_LENGTH) {
    return "Tenant name must be no more than 256 characters.";
  }
  return undefined;
}

export function availableTimezones(current: string) {
  const zones = new Set<string>(Intl.supportedValuesOf("timeZone"));
  if (current && isValidTimezone(current)) zones.add(current);
  zones.delete("UTC");

  const options = Array.from(zones, (value) => {
    const parts = value.replaceAll("_", " ").split("/");
    const place = parts.pop();
    const label = parts.length ? `${place} (${parts.join(", ")})` : value;
    return { value, label };
  });
  options.sort((a, b) => a.label.localeCompare(b.label));
  return [{ value: "UTC", label: "Coordinated Universal Time (UTC)" }, ...options];
}

export function isValidTimezone(timezone: string): boolean {
  if (!timezone) return false;
  const trimmed = timezone.trim();
  if (!trimmed) return false;
  try {
    Intl.DateTimeFormat(undefined, { timeZone: trimmed });
    return true;
  } catch {
    return false;
  }
}
