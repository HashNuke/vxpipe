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

export function availableTimezones(): string[] {
  const zones = Intl.supportedValuesOf("timeZone");
  return zones.includes("UTC") ? zones : ["UTC", ...zones];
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

export function validateTimezone(value: string): string | undefined {
  const trimmed = value.trim();
  if (!trimmed || !isValidTimezone(trimmed)) return "Enter a valid IANA timezone.";
  return undefined;
}
