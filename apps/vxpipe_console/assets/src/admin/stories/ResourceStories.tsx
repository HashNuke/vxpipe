import { NavigationJourney } from "../navigation/NavigationJourney";
import { tenantFixture } from "../tenantFixtures";
import { StoryWorkspace } from "./StoryWorkspace";
import { TenantsStory } from "../TenantsStory";
import { TenantFlowsStory } from "../TenantFlowsStory";
import { FlowCallsStory } from "../FlowCallsStory";
import { TenantServicesStory } from "../TenantServicesStory";
import { callStoryTenant } from "../callStoryTenant";
import { adminStoryRoute } from "../adminStoryRoute";
import { callFixture } from "../callFixtures";
import { flowFixture } from "../flowFixtures";
import { serviceFixture } from "../serviceFixtures";
import { useState, type ComponentProps } from "react";
export function TenantDirectoryStory(props: ComponentProps<typeof TenantsStory>) {
  const state = tenantFixture(props.scenario);
  const tenants = state.status === "ready" ? state.tenants.map(item => ({ ...item, id: item.key })) : [];
  const options = props.scenario === "paginated" ? Array.from({ length: 3 }, (_, page) => tenants.map(item => ({ ...item, id: `${item.id}-${page}`, key: `${item.key}_${page}`, name: page ? `${item.name} ${page + 1}` : item.name }))).flat() : tenants;
  return <NavigationJourney initialPath="/tenants" initialTenants={options} directoryPageSize={props.scenario === "paginated" ? 4 : 25} theme={props.theme} state={state.status} />;
}
export function FlowsPageStory(props: Pick<ComponentProps<typeof TenantFlowsStory>, "scenario" | "theme">) {
  const [page, setPage] = useState(1);
  const route = adminStoryRoute(location.hash);
  const tenant = route.page === "flows" ? callStoryTenant(route.tenantKey) : flowFixture(props.scenario).tenant;
  return <StoryWorkspace path={`/t/${tenant.key}/flows`} tenant={tenant} theme={props.theme}>{navigate => <TenantFlowsStory {...props} tenant={tenant} page={page} onPage={setPage} onNavigate={navigate} />}</StoryWorkspace>;
}
export function CallsPageStory(props: Pick<ComponentProps<typeof FlowCallsStory>, "scenario" | "theme">) {
  const route = adminStoryRoute(location.hash);
  const tenant = route.page === "calls" ? callStoryTenant(route.tenantKey) : callFixture(props.scenario).tenant;
  return <StoryWorkspace path={`/t/${tenant.key}/calls`} tenant={tenant} theme={props.theme}>{navigate => <FlowCallsStory {...props} tenant={tenant} onNavigate={navigate} />}</StoryWorkspace>;
}
export function ServiceInventoryStory(props: ComponentProps<typeof TenantServicesStory>) {
  const route = adminStoryRoute(location.hash);
  const tenant = route.page === "services" ? callStoryTenant(route.tenantKey) : props.tenant ?? serviceFixture(props.scenario).tenant;
  return <StoryWorkspace path={`/t/${tenant.key}/services`} tenant={tenant} theme={props.theme}>{navigate => <TenantServicesStory {...props} tenant={tenant} onNavigate={navigate} />}</StoryWorkspace>;
}
