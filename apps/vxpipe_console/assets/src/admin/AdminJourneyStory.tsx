import { StoryCallBreadcrumbs } from "./stories/StoryCallBreadcrumbs";
import {
  callContext,
  callFixture,
  callsForFlow,
  callsForTenant,
} from "./callFixtures";
import { CallDetailsPage } from "./CallDetailsPage";
import { callDetailsFixtureForCall } from "./callDetailsFixtures";
import { adminStoryHref, callDetailsStoryHref } from "./adminStoryHref";
import { FlowCallsPage } from "./FlowCallsPage";
import { flowFixture, flows } from "./flowFixtures";
import { TenantFlowsPage } from "./TenantFlowsPage";
import { applyCredentialCreation, serviceFixture } from "./serviceFixtures";
import { TenantServicesPage } from "./TenantServicesPage";
import type { AdminStoryRoute } from "./adminStoryRoute";
import type { TenantContext } from "./flowTypes";
import { tenantFixture, tenants } from "./tenantFixtures";
import { TenantsPage } from "./TenantsPage";
import { useAdminStoryNavigation } from "./useAdminStoryNavigation";

function JourneyServicesPage({
  tenant,
  theme,
  navigate,
}: {
  tenant: TenantContext;
  theme: "dark" | "light";
  navigate: (route: AdminStoryRoute) => void;
}) {
  const [state, setState] = useState(() => ({
    ...serviceFixture("populated"),
    tenant,
  }));

  return (
    <TenantServicesPage
      onCreateCredential={(draft) =>
        setState((current) => applyCredentialCreation(current, draft))
      }
      onTestCredential={async () => ({ status: "valid" })}
      onSelectTenant={() => navigate({ page: "call-specs", tenantKey: tenant.key })}
      onSelectTenants={() => navigate({ page: "tenants" })}
      onSelectWorkspace={(destination) =>
        navigate({ page: destination, tenantKey: tenant.key })
      }
      state={state}
      theme={theme}
    />
  );
}

export function AdminJourneyStory({ theme }: { theme: "dark" | "light" }) {
  const { route, navigate } = useAdminStoryNavigation();

  if (route.page === "services") {
    const selectedTenant = tenants.find((tenant) => tenant.key === route.tenantKey) ?? {
      key: route.tenantKey,
      name: route.tenantKey,
    };
    return <JourneyServicesPage key={selectedTenant.key} navigate={navigate} tenant={selectedTenant} theme={theme} />;
  }

  if (route.page === "call-details") {
    const selectedTenant = tenants.find((tenant) => tenant.key === route.tenantKey) ?? {
      key: route.tenantKey,
      name: route.tenantKey,
    };
    const pendingCallContext = callContext(route.callId);
    const selectedCall = pendingCallContext?.calls.find(
      (call) => call.id === route.callId,
    );
    if (!pendingCallContext || !selectedCall) {
      return (
        <CallDetailsPage
          renderNavigationHeader={state => <StoryCallBreadcrumbs state={state} theme={theme} />}
          contextHref={(path) => adminStoryHref(path, theme)}
          state={{
            status: "unavailable",
            tenant: selectedTenant,
            flow: null,
            callId: route.callId,
            flowRevision: null,
            message: "The selected call is not available in this review fixture.",
          }}
          theme={theme}
        />
      );
    }

    return (
      <CallDetailsPage
        renderNavigationHeader={state => <StoryCallBreadcrumbs state={state} theme={theme} />}
        contextHref={(path) => adminStoryHref(path, theme)}
        state={callDetailsFixtureForCall(
          selectedCall,
          pendingCallContext.flow,
          selectedTenant,
        )}
        theme={theme}
      />
    );
  }

  if (route.page === "calls") {
    const selectedTenant = tenants.find((tenant) => tenant.key === route.tenantKey) ?? {
      key: route.tenantKey,
      name: route.tenantKey,
    };

    const flowId = route.flowId;
    const fixture = callFixture("populated");
    const state = {
      ...fixture,
      tenant: selectedTenant,
      flows: flows.map(({ id, name }) => ({ id, name })),
      selectedFlowId: flowId ?? null,
      calls: flowId ? callsForFlow(flowId) : callsForTenant(),
    };

    return (
      <FlowCallsPage
        callHref={(callId) => callDetailsStoryHref(route.tenantKey, callId, theme)}
        onSelectTenant={() =>
          navigate({ page: "call-specs", tenantKey: route.tenantKey })
        }
        onSelectWorkspace={(destination) =>
          navigate({ page: destination, tenantKey: route.tenantKey })
        }
        onSelectFlow={(nextFlowId) =>
          navigate({
            page: "calls",
            tenantKey: route.tenantKey,
            ...(nextFlowId ? { flowId: nextFlowId } : {}),
          })
        }
        onSelectTenants={() => navigate({ page: "tenants" })}
        state={state}
        theme={theme}
      />
    );
  }

  if (route.page === "call-specs") {
    const selectedTenant = tenants.find((tenant) => tenant.key === route.tenantKey) ?? {
      key: route.tenantKey,
      name: route.tenantKey,
    };
    const fixture = flowFixture("populated");
    const state = { ...fixture, tenant: selectedTenant };

    return (
      <TenantFlowsPage
        onSelectFlow={(flowId) =>
          navigate({
            page: "calls",
            tenantKey: route.tenantKey,
            flowId,
          })
        }
        onSelectWorkspace={(destination) =>
          navigate({ page: destination, tenantKey: route.tenantKey })
        }
        onSelectTenants={() => navigate({ page: "tenants" })}
        state={state}
        theme={theme}
      />
    );
  }

  return (
    <TenantsPage
      onSelectTenant={(tenantKey) =>
        navigate({ page: "call-specs", tenantKey })
      }
      state={tenantFixture("populated")}
      theme={theme}
    />
  );
}
import { useState } from "react";
