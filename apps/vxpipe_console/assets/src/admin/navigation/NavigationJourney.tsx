import { AccessFrame } from "../authentication/AccessFrame";
import { AccessStatus } from "../authentication/AccessStatus";
import { accountStatus, passwordChangedNotice } from "../authentication/accountMessages";
import { authenticationFixture } from "../authentication/authenticationFixture";
import { adminStoryPath } from "../adminStoryRoute";
import { shouldInterceptNavigation } from "../shouldInterceptNavigation";
import { ApiKeysPage } from "../apiKeys/ApiKeysPage";
import { apiKeysFixture } from "../apiKeys/apiKeysFixtures";
import { useEffect, useMemo, useState, type ReactNode } from "react";
import { StoryPageBreadcrumbs } from "../stories/StoryPageBreadcrumbs";
import { StoryNavigationContext, storyNavigation, storyPathCrumbs } from "../stories/storyNavigation";
import { AuthenticationJourney } from "../authentication/AuthenticationJourney";
import { AccountPage } from "../authentication/AccountPage";
import { ConnectedClientsView } from "../authentication/ConnectedClientsView";
import { useConnectedClientsFixture } from "../authentication/connectedClientsFixture";
import { AuthenticationView } from "../authentication/AuthenticationView";
import { tenants } from "../authentication/fixtures";
import type { Theme, Tenant, Role, User } from "../authentication/types";
import { TenantDirectoryView } from "./TenantDirectoryView";
import { Pagination } from "../Pagination";
import { TenantCreationForm } from "./TenantCreationPage";
import { TenantFormError } from "./TenantFormError";
import { TenantWebhookKeysView } from "./TenantWebhookKeysView";
import { TenantEditForm } from "./TenantEditPage";
import { canCreateTenants, canWritePlatformServices } from "../authentication/access";
import { AdminLayoutContext } from "../AdminLayoutContext";
import { FlowCallsStory } from "../FlowCallsStory";
import { TenantFlowsStory } from "../TenantFlowsStory";
import { callsForTenant } from "../callFixtures";
import { CallDetailsStory } from "../CallDetailsStory";
import type { TenantApiKey } from "../tenantApiKeys";
import { NavigationAuxiliary } from "./NavigationAuxiliary";
import { DashboardView } from "./DashboardView";
import { navigationFixture, type Persona } from "./navigationFixtures";
import { NavigationShell } from "./NavigationShell";
import { NavigationEditor } from "./NavigationEditor";
import { OnboardingPreview } from "./OnboardingPreview";
import type { SetupProviderId } from "../setupCatalog";
import { NavigationServices } from "./NavigationServices";
import { directoryAccess, landingPath, navigationItems, tenantAccess, visibleTenants } from "./navigationPolicy";
import "./navigation.css";

type WebhookOutcome = "ready" | "pending" | "error";

function WebhookKeysFixture({ outcome }: { outcome: WebhookOutcome }) {
  const [status, setStatus] = useState<WebhookOutcome>("ready");
  const first = "whpk_" + "A".repeat(43) + "=";
  const second = "whpk_" + "B".repeat(42) + "A=";
  const [keys, setKeys] = useState<{ current: string; previous?: string }>({ current: first });
  if (status === "error") return <TenantWebhookKeysView onRetry={() => setStatus("ready")} />;
  return <TenantWebhookKeysView key={keys.previous ?? "single"} busy={status === "pending"} {...keys}
    onConfirm={() => {
      if (outcome !== "ready") return setStatus(outcome);
      setKeys(keys.previous
        ? { current: keys.current }
        : { current: keys.current === first ? second : first, previous: keys.current });
    }} />;
}

export type NavigationState = "ready" | "loading" | "unavailable" | "empty";
export function NavigationJourney({ persona = "all", initialPath = "/", theme = "dark", state = "ready", pickerState = "ready", initialTenants = tenants, directoryPageSize = 25, creationOutcome = "ready", tenantEditOutcome = "ready", initialTenantDetails = {}, identity, initialTenantKeys = {}, recentCallsUnavailable = false, webhookOutcome = "ready" }: {
  webhookOutcome?: WebhookOutcome;
  recentCallsUnavailable?: boolean;
  tenantEditOutcome?: "ready" | "error" | "pending" | "unavailable"; initialTenantDetails?: Record<string, { name: string; timezone: string }>;
  initialTenantKeys?: Record<string, TenantApiKey[]>;
  creationOutcome?: "ready" | "error" | "pending"; directoryPageSize?: number; identity?: { role: Role; user: User }; initialTenants?: Tenant[]; persona?: Persona; initialPath?: string; theme?: Theme; state?: NavigationState; pickerState?: "ready" | "loading" | "unavailable";
}) {
  const [tenantKeys, setTenantKeys] = useState(initialTenantKeys);
  const connections = useConnectedClientsFixture();
  const [directoryTenants, setDirectoryTenants] = useState(initialTenants);
  const [tenantDetails, setTenantDetails] = useState(initialTenantDetails);
  const { user: initialUser, role } = useMemo(() => identity ?? navigationFixture(persona), [identity, persona]);
  const [accountEmail, setAccountEmail] = useState(initialUser.email);
  const user = useMemo(() => ({ ...initialUser, email: accountEmail }), [initialUser, accountEmail]);
  const keysApi = useMemo(() => apiKeysFixture(role, user, directoryTenants), [role, user, directoryTenants]);
  const visible = visibleTenants(role, user, directoryTenants);
  const landing = landingPath(role, user, directoryTenants);
  const entryPath = initialPath === "/" ? landing : initialPath.split("?")[0];
  const [path, setPath] = useState(entryPath);
  const demo = directoryTenants[0];
  const [onboardingPending, setOnboardingPending] = useState(initialPath === "/getting-started");
  const [demoServices, setDemoServices] = useState<SetupProviderId[]>([]);
  const [sampleCreated, setSampleCreated] = useState(false);
  const [selection, setSelection] = useState<string>();
  const [signedOut, setSignedOut] = useState(false);
  const [loginNotice, setLoginNotice] = useState<string>();
  const [tenantSaved, setTenantSaved] = useState(false);
  const [query, setQuery] = useState("");
  const [directoryPage, setDirectoryPage] = useState(1);
  const [filter, setFilter] = useState<string | null>(new URLSearchParams(initialPath.split("?")[1]).get("flow_id"));
  const [phase] = useState(state);
  const [pickerPhase, setPickerPhase] = useState(pickerState);
  const editMatch = path.match(/^\/tenants\/([^/]+)\/edit$/);
  const key = editMatch ? decodeURIComponent(editMatch[1]) : path.startsWith("/t/") ? decodeURIComponent(path.split("/")[2]) : selection;
  const tenant = visible.find(item => item.key === key);
  useEffect(() => {
    const listener = () => {
      const next = window.location.hash.slice(1);
      if (!next && /\/(dashboard|flows|calls)$/.test(entryPath)) {
        setPath(entryPath);
        setFilter(new URLSearchParams(initialPath.split("?")[1]).get("flow_id"));
      }
      else if (next.startsWith("/") && !next.startsWith("/admin")) {
        const [pathname, search] = next.split("?");
        setPath(pathname === "/" ? landing : pathname);
        setFilter(new URLSearchParams(search).get("flow_id"));
      }
    };
    window.addEventListener("popstate", listener);
    return () => window.removeEventListener("popstate", listener);
  }, [entryPath, initialPath, landing]);
  function navigate(next: string, saved = false) {
    setTenantSaved(saved);
    if (tenant) setSelection(tenant.key);
    const resolved = next === "/" ? landing : next;
    setPath(resolved.split("?")[0]); setQuery(""); setFilter(new URLSearchParams(resolved.split("?")[1]).get("flow_id"));
    window.history.pushState({}, "", `#${resolved}`);
    window.dispatchEvent(new Event("storynavigate"));
    window.scrollTo({ top: 0, behavior: "instant" });
  }
  const link = (href: string, label: ReactNode, className?: string) => (
    <a className={className} href={`#${href}`} onClick={event => {
      if (!shouldInterceptNavigation(event)) return;
      event.preventDefault();
      navigate(href);
    }}>{label}</a>
  );
  const shell = (content: ReactNode, activePath = path) => <NavigationShell email={user.email} projectedItems={navigationItems(role, user, tenant)} tenants={visible} selected={tenant} path={activePath} onNavigate={navigate} onLogout={() => { setSignedOut(true); setSelection(undefined); }} theme={theme} pickerState={pickerPhase} onRetry={() => setPickerPhase("ready")}><StoryNavigationContext value={storyNavigation(activePath, navigate, tenant)}>{content}</StoryNavigationContext></NavigationShell>;
  const heading = (title: string, description?: string, action?: ReactNode) => <div className="navigation-heading"><div><h1>{title}</h1>{description ? <p>{description}</p> : null}</div>{action}</div>;
  const context = tenant ? <StoryPageBreadcrumbs items={storyPathCrumbs(path)} /> : null;
  const empty = (title: string, detail: string) => <div className="navigation-empty"><h2>{title}</h2><p>{detail}</p></div>;
  if (signedOut || path.startsWith("/auth/")) return (
    <AuthenticationView
      {...authenticationFixture(initialPath, state, theme)}
      mode={path === "/auth/setup" ? "setup" : path === "/auth/recover" ? "recover" : "login"}
      initialPublicUrl="https://calls.example.test"
      notice={loginNotice}
      onSubmit={async () => { setLoginNotice(undefined); setSignedOut(false); navigate("/"); return {}; }}
    />
  );
  if (/^\/(users|roles)(\/|$)/.test(path) || path === "/platform/installation") return <AuthenticationJourney key={`${persona}-${path}`} actor={role.kind === "superadmin" ? "superadmin" : role.kind === "admin" ? "admin" : "member"} initialPath={path} theme={theme} followLocation={false} renderFrame={(content, authPath) => shell(content, authPath.replace(/^\/admin/, ""))} />;
  if (path === "/account/connections" || path === "/account") return shell(
    <AdminLayoutContext value>
      <AccessFrame theme={theme}>
        {path === "/account/connections" ? <ConnectedClientsView {...connections} headingLevel={1} />
          : entryPath === "/account" && (state === "loading" || state === "unavailable")
            ? <AccessStatus unavailable={state === "unavailable"} {...accountStatus} />
            : <AccountPage initialEmail={user.email} role={{ name: role.name, kind: role.kind }}
                onSave={async (email, _currentPassword, newPassword) => {
                  setAccountEmail(email);
                  if (newPassword) {
                    setLoginNotice(passwordChangedNotice);
                    setSignedOut(true);
                    navigate("/auth/login");
                    setSelection(undefined);
                  }
                  return {};
                }} />}
      </AccessFrame>
    </AdminLayoutContext>
  );
  if (path.endsWith("/editor") && tenant && tenantAccess(role, user, tenant, "flows") !== "none") return <NavigationEditor tenant={tenant} readOnly={tenantAccess(role, user, tenant, "flows") !== "write"} theme={theme} backPath={`/t/${tenant.key}/flows`} onNavigate={navigate} />;
  if (/\/calls\/[^/]+$/.test(path)) return <CallDetailsStory scenario={tenant && tenantAccess(role, user, tenant, "calls") !== "none" ? "ended" : "unavailable"} theme={theme} />;
  if (/^\/platform\/services(?:\/|$)/.test(path) && !navigationItems(role, user).platform.some(item => item.href === "/platform/services")) return shell(<main>{heading("Access unavailable")}{empty("Permission required", "Your role does not allow this action.")}</main>);
  if (/^\/platform\/services(?:\/|$)/.test(path)) return shell(<NavigationServices tenant={tenants[0]} platform canManagePlatform={canWritePlatformServices(role)} readOnly={!canWritePlatformServices(role)} onNavigate={navigate} />);
  if (["/getting-started", "/samples/voice", "/samples/transfer"].includes(path) && !canCreateTenants(role)) return shell(<main>{heading("Access unavailable")}{empty("Permission required", "Your role does not allow platform sample setup.")}</main>);
  if (path === "/diagnostics" && !role.kind && !role.grants.some(grant => grant.permission === "diagnostics.read")) return shell(<main>{heading("Access unavailable")}{empty("Permission required", "Your role does not allow diagnostics.")}</main>);
  if (["/diagnostics", "/samples/voice", "/samples/transfer"].includes(path)) return shell(<main>{heading(path === "/diagnostics" ? "Diagnostics" : path === "/samples/voice" ? "Voice console" : "Human transfer desk")}
    {path === "/diagnostics" ? <>{empty("Reporter offline", "The bounded diagnostics collector could not be reached. Call traffic is unaffected; check the Console supervision tree, then reload this page.")}<div className="navigation-shortcuts">{link("/samples/voice", "Voice console")}</div></>
    : <>{empty("Disconnected", path === "/samples/transfer" ? "In the caller console, ask the agent for human support. Then connect this desk to hear the private briefing before you accept." : "Choose a flow and configure its services before starting a voice call.")}<div className="navigation-shortcuts">{link("/getting-started", "Prepare a sample call")}{link(path === "/samples/voice" ? "/samples/transfer" : "/samples/voice", path === "/samples/voice" ? "Human transfer desk" : "Voice console")}</div></>}
  </main>);
  if (path === "/api-keys" || path === "/api-keys/new") {
    const permitted = navigationItems(role, user).platform.some(item => item.href === "/api-keys");
    return shell(permitted ? <ApiKeysPage key={path} api={keysApi} initialCreating={path.endsWith("/new")} onCreatingChange={creating => navigate(creating ? "/api-keys/new" : "/api-keys")} /> : <main>{heading("Access unavailable")}</main>);
  }
  if (demo && (path === "/getting-started" || (onboardingPending && path === `/t/${demo.key}/dashboard`))) {
    return shell(<OnboardingPreview tenant={demo} connected={demoServices} installed={sampleCreated}
      onConnect={id => setDemoServices(current => current.includes(id) ? current : [...current, id])}
      onInstall={() => setSampleCreated(true)}
      onDashboard={async () => { setOnboardingPending(false); navigate(`/t/${demo.key}/dashboard`); }} />);
  }
  const back = link("/tenants", "Back to tenants");
  if (path === "/tenants/new") return shell(canCreateTenants(role) ? <TenantCreationForm onCancel={() => navigate("/tenants")} onCreate={async name => {
    if (creationOutcome === "error") throw new Error("Storybook creation unavailable");
    if (creationOutcome === "pending") await new Promise<void>(() => {});
    const next = { id: `example-${directoryTenants.length}`, key: `example_tenant_${directoryTenants.length}`, createdAt: new Date().toISOString(), name };
    setDirectoryTenants(current => [...current, next]); navigate(`/t/${next.key}/dashboard`);
  }} /> : <TenantFormError reason="creation" back={back} />);
  if (path === "/tenants" || path === "/my-tenants") {
    const title = "Tenants";
    const allowed = directoryAccess(role);
    const matching = !allowed || phase === "empty" ? [] : visible.filter(item => `${item.name} ${item.key}`.toLowerCase().includes(query.toLowerCase()));
    const count = matching.length;
    const pages = Math.ceil(count / directoryPageSize);
    return shell(<TenantDirectoryView title={title} justSaved={tenantSaved} state={!allowed ? "no-access" : phase === "empty" ? "ready" : phase}
      tenants={matching.slice((directoryPage - 1) * directoryPageSize, directoryPage * directoryPageSize).map(item => ({ ...item, canSetup: tenantAccess(role, user, item, "tenant_services") === "write", canEdit: canCreateTenants(role) }))}
      query={query} onQueryChange={value => { setQuery(value); setDirectoryPage(1); }} canCreate={canCreateTenants(role)}
      link={(href, children, label) => <a href={`#${href}`} aria-label={label} onClick={event => { event.preventDefault(); navigate(href); }}>{children}</a>}
      pagination={pages > 1 ? <Pagination ariaLabel="Tenant pages" pagination={{ label: `Page ${directoryPage} of ${pages}`, hasPrevious: directoryPage > 1, hasNext: directoryPage < pages }} onPrevious={() => setDirectoryPage(value => value - 1)} onNext={() => setDirectoryPage(value => value + 1)} /> : null}
    />);
  }
  if (editMatch) {
    const editKey = decodeURIComponent(editMatch[1]);
    const editTenant = visible.find((item) => item.key === editKey);
    if (!canCreateTenants(role)) return shell(<TenantFormError reason="editing" back={back} />);
    if (!editTenant) return shell(<TenantFormError reason="missing" back={back} />);
    if (tenantEditOutcome === "unavailable") return shell(<TenantFormError reason="unavailable" back={back} />);
    const detail = tenantDetails[editKey] ?? { name: editTenant.name, timezone: "UTC" };
    const webhookKeys = tenantAccess(role, user, editTenant, "tenant_services") === "write"
      ? <WebhookKeysFixture key={webhookOutcome} outcome={webhookOutcome} /> : null;
    return shell(<TenantEditForm key={editKey} webhookKeys={webhookKeys} tenantKey={editKey} initialName={detail.name} initialTimezone={detail.timezone}
      onCancel={() => navigate("/tenants")}
      onSave={async (input) => {
        if (tenantEditOutcome === "error") throw new Error("Storybook save unavailable");
        if (tenantEditOutcome === "pending") await new Promise<void>(() => {});
        setDirectoryTenants((current) => current.map((item) => item.key === editKey ? { ...item, name: input.name } : item));
        setTenantDetails((current) => ({ ...current, [editKey]: { name: input.name, timezone: input.timezone } }));
        navigate("/tenants", true);
      }} />);
  }
  if (!tenant) return shell(<main>{heading("Workspace unavailable")}{empty("Tenant access unavailable", "This tenant may no longer be available to you. Choose another tenant to continue.")}</main>);
  const leaf = path.split("/")[3];
  const nav = navigationItems(role, user, tenant).tenant;
  const canCalls = tenantAccess(role, user, tenant, "calls") !== "none";
  if (leaf === "dashboard") {
    const state = phase === "empty" ? "ready" : phase;
    const recentCalls = !canCalls || state !== "ready" ? undefined
      : recentCallsUnavailable ? { status: "unavailable" as const }
      : { status: "ready" as const, calls: phase === "empty" ? [] : callsForTenant().slice(0, 5) };
    return shell(<DashboardView
      tenant={{ name: tenant.name, dashboardPath: path, timezone: tenantDetails[tenant.key]?.timezone }}
      state={state}
      recentCalls={recentCalls}
      callsPath={`/t/${tenant.key}/calls`}
      callHref={callId => `?id=vxpipe-console-calls-history--ended&viewMode=story&args=theme:${theme}#${adminStoryPath({ page: "call-details", tenantKey: tenant.key, callId })}`}
      link={link}
    />);
  }
  if (!["api-keys", "samples", "legacy-services"].includes(leaf) && !nav.some(item => item.href === path || (leaf === "services" && path.startsWith(`${item.href}/`)))) return shell(<main>{context}{heading("Access unavailable")}{empty("Permission required", "Your role does not allow this action for this tenant.")}</main>);
  if (leaf === "services") return shell(<main><NavigationServices key={tenant.key} tenant={tenant} canManagePlatform={canWritePlatformServices(role)} canReadKeys={tenantAccess(role, user, tenant, "tenant_api_keys") !== "none"} readOnly={tenantAccess(role, user, tenant, "tenant_services") !== "write"} onNavigate={navigate} /></main>);
  if ((leaf === "legacy-services" && tenantAccess(role, user, tenant, "tenant_services") === "none") || (leaf === "api-keys" && tenantAccess(role, user, tenant, "tenant_api_keys") === "none") || (leaf === "samples" && (!canCreateTenants(role) || tenantAccess(role, user, tenant, "flows") !== "write"))) return shell(<main>{heading("Access unavailable")}{empty("Permission required", "Your role does not allow this action.")}</main>);
  if (["api-keys", "samples", "legacy-services"].includes(leaf)) return shell(<>{!["api-keys", "legacy-services"].includes(leaf) ? context : null}<NavigationAuxiliary keys={tenantKeys[tenant.key] ?? []} onKeysChange={keys => setTenantKeys(current => ({ ...current, [tenant.key]: keys }))} canReadKeys={tenantAccess(role, user, tenant, "tenant_api_keys") !== "none"} readOnly={tenantAccess(role, user, tenant, "tenant_services") !== "write"} key={`${tenant.key}-${leaf}`} page={leaf} tenant={tenant} onNavigate={navigate} /></>);
  if (leaf === "flows") return shell(
    <AdminLayoutContext value>
      <TenantFlowsStory
        tenant={{ key: tenant.key, name: tenant.name, timezone: tenantDetails[tenant.key]?.timezone }}
        scenario={phase === "ready" ? "populated" : phase}
        canCreate={tenantAccess(role, user, tenant, "flows") === "write"}
        theme={theme}
        onNavigate={navigate}
      />
    </AdminLayoutContext>,
  );
  return shell(
    <AdminLayoutContext value>
      <FlowCallsStory
        key={tenant.key}
        tenant={{ key: tenant.key, name: tenant.name, timezone: tenantDetails[tenant.key]?.timezone }}
        scenario={phase === "ready" ? "populated" : phase}
        theme={theme}
        filter={filter}
        onFilter={id => navigate(`/t/${tenant.key}/calls${id ? `?flow_id=${encodeURIComponent(id)}` : ""}`)}
        onNavigate={navigate}
      />
    </AdminLayoutContext>,
  );
}
