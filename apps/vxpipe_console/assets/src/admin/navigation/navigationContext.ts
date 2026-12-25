import { createContext, useContext } from "react";
import { NavigationApi, type NavigationData, type NavigationTenant } from "./navigationApi";
import type { Role, User } from "../authentication/types";
import { tenantSettingsLink, type NavigationItem } from "./navigationPolicy";

export const NavigationContext = createContext<{
  sessionUnavailable: boolean; session?: { user: User; role: Role }; api: NavigationApi; data: NavigationData; refresh: () => void; fail: (error: unknown) => void;
} | null>(null);
export function useConsoleNavigation() {
  const context = useContext(NavigationContext);
  if (!context) throw new Error("Console navigation is unavailable");
  return context;
}
export function tenantItems(tenant: NavigationTenant | null): NavigationItem[] {
  if (!tenant) return [];
  const caps = tenant.capabilities;
  return [
    ...(caps.calls.read ? [{ label: "Calls", href: `/t/${tenant.key}/calls` }] : []),
    ...(caps.flows.read ? [{ label: "Flows", href: `/t/${tenant.key}/flows` }] : []),
    ...(caps.services.read || caps.api_keys.read ? [{ label: "Services", href: `/t/${tenant.key}/services` }] : []),
    ...(tenant.canEdit ? [tenantSettingsLink(tenant.key)] : []),
  ];
}

export function projectionAllowsPath(data: NavigationData, pathname: string): boolean {
  const path = pathname.replace(/\/+$/, "");
  if (data.tenant && path === `/t/${data.tenant.key}/getting-started`) {
    return data.tenant.canEdit === true && data.tenant.capabilities.services.read;
  }
  if (path.startsWith("/t/")) return path === data.tenant?.dashboardPath || tenantItems(data.tenant).some(item => item.href === path || (item.href.endsWith("/services") && path.startsWith(`${item.href}/`)));
  return platformAllowsPath(data.platform, path);
}

export function platformAllowsPath(platform: NavigationItem[], path: string): boolean {
  if (/^\/(api-keys|users|roles)(\/|$)/.test(path) || /^\/platform\/services(\/|$)/.test(path)) return platform.some(item => path === item.href || path.startsWith(`${item.href}/`));
  return true;
}
