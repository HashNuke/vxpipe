const timestampFormatter = new Intl.DateTimeFormat(undefined, {
  day: "numeric",
  hour: "numeric",
  minute: "2-digit",
  month: "short",
  year: "numeric",
});

export function formatAdminTimestamp(value: string) {
  return timestampFormatter.format(new Date(value));
}

const localTimestampFormatter = new Intl.DateTimeFormat(undefined, {
  dateStyle: "full",
  timeStyle: "long",
});

export function formatAdminLocalTimestamp(value: string) {
  return localTimestampFormatter.format(new Date(value));
}

const callFormatters = new Map<string, {display: Intl.DateTimeFormat; tooltip: Intl.DateTimeFormat}>();

function forTenantZone(timezone: string) {
  let formatters = callFormatters.get(timezone);
  if (!formatters) {
    formatters = {
      display: new Intl.DateTimeFormat("en-US", {
        month: "short", day: "numeric", year: "numeric", hour: "2-digit", minute: "2-digit",
        hour12: true, timeZone: timezone,
      }),
      tooltip: new Intl.DateTimeFormat(undefined, { dateStyle: "full", timeStyle: "long", timeZone: timezone }),
    };
    callFormatters.set(timezone, formatters);
  }
  return formatters;
}

export function formatTenantCallTimestamp(value: string, timezone: string) {
  return forTenantZone(timezone).display.format(new Date(value))
    .replace(/\s([AP]M)$/, (_, period: string) => period.toLowerCase());
}

export function formatTenantCallTooltip(value: string, timezone: string) {
  return forTenantZone(timezone).tooltip.format(new Date(value));
}

const callTimestampFormatter = new Intl.DateTimeFormat("en-US", {
  month: "short", day: "numeric", year: "numeric", hour: "2-digit", minute: "2-digit", hour12: true,
});

export function formatCallTimestamp(value: string) {
  return callTimestampFormatter.format(new Date(value)).replace(/\s([AP]M)$/, (_, period: string) => period.toLowerCase());
}
