import { useState } from "react";
import { AdminLayoutContext } from "../AdminLayoutContext";
import { TenantServicesStory } from "../TenantServicesStory";
import { SampleRecipesPage } from "../SampleRecipesPage";
import type { SetupProviderId, SetupTenant } from "../setupCatalog";
import type { SampleRecipe } from "../sampleRecipes";
export function NavigationAuxiliary({ page, tenant, onNavigate, readOnly = false, canReadKeys = true }: { canReadKeys?: boolean; readOnly?: boolean; page: string; tenant: SetupTenant; onNavigate: (path: string) => void }) {
  const [provider, setProvider] = useState<SetupProviderId>("google");
  const [installed, setInstalled] = useState<SampleRecipe["id"][]>([]);
  return <AdminLayoutContext.Provider value={true}>
    {page === "legacy-services" ? <TenantServicesStory scenario="populated" theme="dark" tenant={tenant} canReadCredentials={canReadKeys} readOnly={readOnly} />
    : <main className="tenant-setup"><SampleRecipesPage tenantName={tenant.name} connections={[{ provider: "deepgram", status: "connected" }, { provider: "google", status: "connected" }]} installed={installed} modelProvider={provider} onModelProvider={setProvider} onServices={() => onNavigate(`/t/${tenant.key}/services`)} onTry={recipe => setInstalled(current => [...new Set([...current, recipe.id])])} /></main>}
  </AdminLayoutContext.Provider>;
}
