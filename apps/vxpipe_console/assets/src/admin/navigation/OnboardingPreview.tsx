import { storySetupProviders } from "../stories/morseProviderFixture";
import { useMemo, useState } from "react";
import { AdminLayoutContext } from "../AdminLayoutContext";
import { OnboardingConnections } from "../OnboardingConnections";
import { OnboardingPage } from "../OnboardingPage";
import { ScopedServicesApp } from "../../ScopedServicesApp";
import { tenantDirectoryFixture } from "../stories/tenantDirectoryFixture";
import { onboardingProvider } from "../onboardingFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { installedSetupProviders, voiceServicesReady, type SetupProviderId } from "../setupCatalog";
import type { Tenant } from "../authentication/types";

export function OnboardingPreview({ tenant, namedTenant, connected, canEdit = true, canEditApplications = true, onConnect, onDashboard }: {
  tenant: Tenant;
  namedTenant?: boolean;
  connected: SetupProviderId[];
  canEdit?: boolean;
  canEditApplications?: boolean;
  onConnect: (id: SetupProviderId) => void;
  onDashboard: () => Promise<void>;
}) {
  const [directory] = useState(() => tenantDirectoryFixture({
      tenant, providers: storySetupProviders().map(provider => provider.id),
      services: connected.map(provider => ({ provider })),
    }));
  const fetchImpl = useMemo(() => async (input: RequestInfo | URL, init?: RequestInit) => {
      const response = await directory(input, init);
      if (response.ok && init?.method === "POST" && String(input).endsWith("/credentials")) {
        onConnect(JSON.parse(String(init.body)).provider);
      }
      if (response.ok && init?.method === "PATCH" && String(input).endsWith("/telnyx-connection") && JSON.parse(String(init.body)).credentials) onConnect("telnyx");
      return response;
    }, [directory, onConnect]);
  const providers = installedSetupProviders(Object.fromEntries(storySetupProviders().map(provider => [
    provider.id, ["credential", ...provider.capabilities.map(capability => capability === "s2s" ? "sts" : capability)],
  ])), modelCatalogFixture);
  const visible = connected.filter(id => providers.some(provider => provider.id === id));
  const connections = visible.map(provider => ({ provider, name: provider, status: "connected" as const, source: "tenant" as const }));
  const servicesReady = voiceServicesReady(connections, providers);
  return <AdminLayoutContext.Provider value>
    <OnboardingPage mcpEndpoint="https://vxpipe.example/mcp" state={{
      namedTenant,
      tenant: { status: "ready", key: tenant.key, name: tenant.name },
      providers: visible.flatMap(provider => provider === "vertex_ai" ? [] : [onboardingProvider(provider, "valid")]),
      servicesReady,
    }} onDashboard={onDashboard}
      serviceControls={<ScopedServicesApp inline canEdit={canEdit} canEditApplications={canEditApplications} scope={{ kind: "tenant", tenantKey: tenant.key, tenantName: tenant.name }}
        csrfToken="fixture" fetchImpl={fetchImpl} onNavigate={() => undefined}
        renderInventory={({ onManage }) => <OnboardingConnections providers={providers} connections={connections} onManage={canEdit ? onManage : undefined} />} />} />
  </AdminLayoutContext.Provider>;
}
