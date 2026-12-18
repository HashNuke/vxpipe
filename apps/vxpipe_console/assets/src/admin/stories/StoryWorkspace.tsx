import { useEffect, useState, type ReactNode } from "react";
import { StoryPageBreadcrumbs } from "./StoryPageBreadcrumbs";
import { StoryNavigationContext, storyNavigation, storyPathCrumbs } from "./storyNavigation";
import { AdminLayoutContext } from "../AdminLayoutContext";
import type { TenantApiKey } from "../tenantApiKeys";
import { NavigationJourney } from "../navigation/NavigationJourney";
import { NavigationShell } from "../navigation/NavigationShell";
import { navigationFixture } from "../navigation/navigationFixtures";
import { navigationItems, visibleTenants } from "../navigation/navigationPolicy";
import { tenants as defaultTenants } from "../authentication/fixtures";
import type { Role, Tenant, Theme, User } from "../authentication/types";

/** Compose fixture page states with the same shell used by the Console. */
export function StoryWorkspace({ children, path, tenant, theme = "dark", user, role, initialTenantKeys, onNavigate, onWorkspaceNavigate, onLogout, tenantOptions = defaultTenants, breadcrumbs = !/\/(?:services|legacy-services|api-keys)(?:\/new)?$/.test(path) }: {
  breadcrumbs?: boolean;
  children: ReactNode | ((navigate: (path: string) => void) => ReactNode);
  tenantOptions?: Tenant[]; path: string; tenant?: { key: string; name: string }; theme?: Theme;
  initialTenantKeys?: Record<string, TenantApiKey[]>;
  onWorkspaceNavigate?: (path: string) => boolean; user?: User; role?: Role; onNavigate?: (path: string) => void; onLogout?: () => void;
}) {
  const [destination, setDestination] = useState<string>();
  const [entryHash] = useState(() => window.location.hash);
  useEffect(() => {
    const restore = (event: PopStateEvent) => {
      if (event.state?.workspaceOrigin === path) setDestination(window.location.hash.slice(1));
      else if (event.state?.workspaceReturn === path || window.location.hash === entryHash) setDestination(undefined);
    };
    window.addEventListener("popstate", restore);
    return () => window.removeEventListener("popstate", restore);
  }, [entryHash, path]);
  const fixture = navigationFixture("all");
  const actor = user ?? fixture.user;
  const authority = role ?? fixture.role;
  const tenants: Tenant[] = tenant && !tenantOptions.some(item => item.key === tenant.key)
    ? [{ ...tenant, id: tenant.key }, ...tenantOptions] : tenantOptions;
  const navigate = (next: string) => {
    if (onWorkspaceNavigate?.(next)) return;
    if (onNavigate && (/^\/(users|roles|account)(\/|$)/.test(next) || next === "/platform/installation")) onNavigate(next);
    else {
      window.history.pushState({ workspaceOrigin: path }, "", `#${next}`);
      setDestination(next);
    }
  };
  if (destination) return <NavigationJourney key={destination} initialPath={destination} initialTenantKeys={initialTenantKeys} initialTenants={tenants} identity={{ directoryAccess: true, user: actor, role: authority }} theme={theme} />;
  const selected = tenant ? { ...tenant, id: tenant.key } : undefined;
  return <NavigationShell theme={theme} path={path} email={actor.email} projectedItems={navigationItems(authority, actor, selected)}
    tenants={visibleTenants(authority, actor, tenants)} selected={selected}
    onNavigate={navigate} onLogout={onLogout ?? (() => setDestination("/auth/login"))} onRetry={() => undefined}>
    <StoryNavigationContext value={storyNavigation(path, navigate, tenant)}><AdminLayoutContext value>
      {breadcrumbs && <StoryPageBreadcrumbs items={storyPathCrumbs(path)} />}
      {typeof children === "function" ? children(navigate) : children}
    </AdminLayoutContext></StoryNavigationContext>
  </NavigationShell>;
}
