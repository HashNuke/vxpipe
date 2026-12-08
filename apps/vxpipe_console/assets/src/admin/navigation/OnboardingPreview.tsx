import { useState } from "react";
import { AdminLayoutContext } from "../AdminLayoutContext";
import { OnboardingConnections } from "../OnboardingConnections";
import { OnboardingPage } from "../OnboardingPage";
import { StoryProviderDialog } from "../mcpStories/StoryProviderDialog";
import { onboardingProvider, onboardingSamples } from "../onboardingFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { installedSetupProviders, receptionistReady, setupProviders, type SetupProviderId } from "../setupCatalog";
import type { Tenant } from "../authentication/types";

export function OnboardingPreview({ tenant, connected, installed, onConnect, onInstall, onDashboard, onManageServices }: {
  tenant: Tenant;
  connected: SetupProviderId[];
  installed: boolean;
  onConnect: (id: SetupProviderId) => void;
  onInstall: () => void;
  onDashboard: () => Promise<void>;
  onManageServices: () => void;
}) {
  const [selected, setSelected] = useState<SetupProviderId | null>(null);
  const [applicationId, setApplicationId] = useState("");
  const providers = installedSetupProviders(Object.fromEntries(setupProviders.map(provider => [
    provider.id, ["credential", ...provider.capabilities.map(capability => capability === "s2s" ? "sts" : capability)],
  ])), modelCatalogFixture);
  const connections = connected.map(provider => ({ provider, name: provider, status: "connected" as const, source: "tenant" as const }));
  const ready = receptionistReady(connections, providers);
  return <AdminLayoutContext.Provider value>
    <OnboardingPage state={{
      tenant: { status: "ready", key: tenant.key, name: tenant.name },
      providers: connected.flatMap(provider => provider === "vertex_ai" ? [] : [onboardingProvider(provider, "valid")]),
      samples: { status: installed ? "complete" : ready ? "ready" : "blocked", items: onboardingSamples },
    }} onDashboard={onDashboard} onInstallSamples={onInstall} onManageServices={onManageServices}
      serviceControls={<OnboardingConnections providers={providers} connections={connections} onManage={setSelected} />} />
    {selected && <StoryProviderDialog state={{ provider: selected, status: "idle" }} scope={{ kind: "tenant", tenantKey: tenant.key, tenantName: tenant.name }}
      providers={providers} connections={connections} applicationId={applicationId} onSaveApplication={setApplicationId}
      onClose={() => setSelected(null)} onTest={async () => ({ status: "valid" })}
      onSubmit={draft => { onConnect(draft.provider); setSelected(null); }} />}
  </AdminLayoutContext.Provider>;
}
