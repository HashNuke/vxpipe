export function formatAdminDate(value: string, timeZone = "UTC") {
  return new Intl.DateTimeFormat(undefined, {
    timeZone,
    day: "numeric",
    month: "short",
    year: "numeric",
  }).format(new Date(value));
}
