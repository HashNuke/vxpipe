import { AdminLayoutContext } from "../AdminLayoutContext";
import { useMemo } from "react";
import { DirectoryRouter } from "../integrations/DirectoryRouter";
import { IntegrationsApp } from "../../IntegrationsApp";
import { tenantDirectoryFixture } from "../integrations/tenantDirectoryFixture";
import type { SetupTenant } from "../setupCatalog";

export function NavigationServices({ tenant, platform = false, readOnly = false, canEditCredentials = !readOnly, onNavigate, category, configured = true }: {
  tenant: SetupTenant; platform?: boolean; readOnly?: boolean; onNavigate: (path: string) => void;
  canEditCredentials?: boolean; category?: string; configured?: boolean;
}) {
  const fetchImpl = useMemo(() => tenantDirectoryFixture({
    tenant, platform, readOnly: !canEditCredentials, canManage: !readOnly, providers: ["google", "deepgram", "rime", "telnyx", "twilio"],
    services: configured ? [{ provider: "google", inherited: !platform }, { provider: "deepgram" },
      ...(platform ? [{ provider: "telnyx" }] : [])] : [],
  }), [tenant, platform, readOnly, canEditCredentials, configured]);
  const path = platform ? "/platform/services" : `/t/${tenant.key}/services`;
  return <AdminLayoutContext value><DirectoryRouter onNavigate={onNavigate} path={category ? path + "/" + category : path}>
    <IntegrationsApp scope={platform ? { kind: "platform" } : { kind: "tenant", tenantKey: tenant.key, tenantName: tenant.name }}
      canEdit={canEditCredentials} canEditApplications={!readOnly} canManageMcps={!readOnly} csrfToken="fixture" fetchImpl={fetchImpl} onNavigate={onNavigate} />
  </DirectoryRouter></AdminLayoutContext>;
}
