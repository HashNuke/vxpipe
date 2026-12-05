export function mcpApiPrefix(tenantKey: string | null): string {
  return tenantKey === null ? "/api/platform" : `/api/tenants/${encodeURIComponent(tenantKey)}`;
}

export function servicesPath(tenantKey: string | null): string {
  return tenantKey === null ? "/platform/services" : `/t/${encodeURIComponent(tenantKey)}/services`;
}
