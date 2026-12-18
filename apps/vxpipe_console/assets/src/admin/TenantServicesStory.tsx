import { pendingResponse } from "./stories/pendingResponse";
import { useMemo } from "react";
import { DirectoryRouter } from "./integrations/DirectoryRouter";
import { IntegrationsApp } from "../IntegrationsApp";
import { serviceFixture, type ServiceFixtureScenario } from "./serviceFixtures";
import { tenantDirectoryFixture } from "./stories/tenantDirectoryFixture";
import type { SetupTenant } from "./setupCatalog";

const submitStates = ["validation-error", "submission-pending", "save-failure", "duplicate-conflict", "save-success"];

function inventory(scenario: ServiceFixtureScenario, tenant: SetupTenant, readOnly: boolean) {
  const state = serviceFixture(["loading", "unavailable"].includes(scenario) ? "populated" : scenario);
  const services = state.status === "ready" ? state.services.filter(item => item.provider !== "google" || !submitStates.includes(scenario))
    .map(item => ({ provider: item.provider, name: item.credentialName ?? item.provider })) : [];
  const directory = tenantDirectoryFixture({ tenant, readOnly, services,
    providers: ["google", "twilio", "deepgram", "telnyx"], outageOnce: scenario === "partial" });
  let first = true;
  return async (input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input);
    if (path.includes("/integrations?") && first) {
      first = false;
      if (scenario === "loading") return pendingResponse(init?.signal);
      if (scenario === "unavailable") return new Response(null, { status: 503 });
    }
    if (path.endsWith("/credentials") && init?.method === "POST") {
      if (scenario === "submission-pending") return pendingResponse(init?.signal);
      if (scenario === "save-failure") return new Response(null, { status: 503 });
      if (scenario === "duplicate-conflict") return new Response(null, { status: 409 });
      if (scenario === "validation-error") return new Response(null, { status: 422 });
    }
    return directory(input, init);
  };
}

export function TenantServicesStory({ scenario, tenant, readOnly = false, onNavigate = () => undefined }: {
  scenario: ServiceFixtureScenario;
  theme: "dark" | "light";
  onNavigate?: (path: string) => void;
  tenant?: SetupTenant;
  readOnly?: boolean;
}) {
  const selected = useMemo(() => tenant ?? serviceFixture(scenario).tenant, [tenant, scenario]);
  const fetchImpl = useMemo(() => inventory(scenario, selected, readOnly), [scenario, selected, readOnly]);
  const leaf = submitStates.includes(scenario) ? "/ai" : scenario === "partial" ? "/calendar" : "";
  return <DirectoryRouter onNavigate={onNavigate} path={`/t/${selected.key}/services${leaf}`}>
    <IntegrationsApp scope={{ kind: "tenant", tenantKey: selected.key, tenantName: selected.name }}
      csrfToken="fixture" canEdit={!readOnly} canManageMcps={!readOnly} fetchImpl={fetchImpl} onNavigate={onNavigate} />
  </DirectoryRouter>;
}
