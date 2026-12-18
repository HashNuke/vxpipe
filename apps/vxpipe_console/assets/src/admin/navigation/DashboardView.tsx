import type { ReactNode } from "react";
import type { CallDirectoryItem } from "../callTypes";
import { RecentCalls } from "./RecentCalls";
import { DirectoryEmpty, DirectorySkeleton } from "./TenantDirectoryView";

type DashboardViewProps = {
  tenant?: { name: string; dashboardPath: string; timezone?: string };
  state: "loading" | "unavailable" | "ready";
  recentCalls?: { status: "unavailable" } | { status: "ready"; calls: CallDirectoryItem[] };
  callsPath: string;
  callHref: (id: string) => string;
  link: (href: string, label: string) => ReactNode;
};

export function DashboardView({ tenant, state, recentCalls, callsPath, callHref, link }: DashboardViewProps) {
  return (
    <main aria-busy={state === "loading" || undefined}>
      {tenant && <div className="navigation-context">{link(tenant.dashboardPath, tenant.name)}</div>}
      <div className="navigation-heading">
        <div><h1>Dashboard</h1><p>Your tenant workspace.</p></div>
      </div>
      {state === "unavailable" && (
        <div role="alert">
          <DirectoryEmpty title="Dashboard unavailable">Your workspace could not be loaded.</DirectoryEmpty>
        </div>
      )}
      {state === "loading" && <DirectorySkeleton label="Loading dashboard" />}
      {state === "ready" && recentCalls && (
        <section aria-label="Recent calls">
          <div className="navigation-section-title">
            <h2>Recent calls</h2>
            {link(callsPath, "View all calls")}
          </div>
          {recentCalls.status === "unavailable" ? (
            <div role="alert">
              <DirectoryEmpty title="Recent calls unavailable">
                The call directory could not be loaded. Your other workspace tools are available.
              </DirectoryEmpty>
            </div>
          ) : recentCalls.calls.length ? (
            <RecentCalls timezone={tenant?.timezone} calls={recentCalls.calls} callHref={callHref} />
          ) : (
            <DirectoryEmpty title="No calls yet">Calls will appear here when this tenant starts receiving traffic.</DirectoryEmpty>
          )}
        </section>
      )}
    </main>
  );
}
