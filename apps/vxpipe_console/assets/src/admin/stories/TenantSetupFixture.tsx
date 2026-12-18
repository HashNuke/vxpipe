import { useMemo, useState } from "react";
import { IntegrationsApp } from "../../IntegrationsApp";
import { DirectoryRouter } from "../integrations/DirectoryRouter";
import { tenantDirectoryFixture } from "../integrations/tenantDirectoryFixture";
import { OnboardingPage } from "../OnboardingPage";
import type { OnboardingScenario } from "../OnboardingStory";
import type { SipPreview } from "../mcpStories/sipFixtures";
import type { SetupTenant } from "../setupCatalog";
import { storySetupProviders } from "./morseProviderFixture";
import { StoryWorkspace } from "./StoryWorkspace";

type Props = { theme: "dark" | "light"; scenario: OnboardingScenario; sipPreview?: SipPreview };

function tenantFor(scenario: OnboardingScenario) {
  if (scenario === "renamed-tenant") return { key: "acme-support", name: "Acme Support" };
  if (scenario === "new-tenant-setup") return { key: "customer-care", name: "Customer Care" };
  return { key: "DemoTenant000001", name: "Demo" };
}

function fixture(tenant: SetupTenant, scenario: OnboardingScenario, sipPreview?: SipPreview) {
  const inherited = ["telnyx-inherited", "telnyx-inherited-empty", "telnyx-credentials-override", "telnyx-application-override", "inherited-services"].includes(scenario);
  const local = ["telnyx-override", "telnyx-connected", "telnyx-ai-only", "tenant-override"].includes(scenario);
  const shared = ["inherited-services", "tenant-override", "tenant-override-error"].includes(scenario);
  const speech = ["speech-connected", "renamed-tenant", "ready-for-samples", "multiple-providers", "rime",
    "validating", "validation-error", "provider-unavailable"].includes(scenario);
  const directory = tenantDirectoryFixture({
    tenant, providers: storySetupProviders().map(row => row.id),
    services: [
      ...(shared || speech ? [{ provider: "deepgram", inherited: shared, invalid: scenario === "tenant-override-error" }] : []),
      ...(shared || ["ready-for-samples", "multiple-providers"].includes(scenario) ? [{ provider: "google", inherited: shared }] : []),
      ...(["rime", "multiple-providers"].includes(scenario) ? [{ provider: "rime" }] : []),
      ...(inherited || local ? [{ provider: "telnyx", inherited }] : []),
    ],
    telnyx: {
      shared: (inherited && scenario !== "telnyx-inherited-empty") || ["telnyx-credentials-override", "telnyx-override", "tenant-override"].includes(scenario),
      application: (local && scenario !== "telnyx-ai-only") || scenario === "telnyx-application-override",
      aiOnly: scenario === "telnyx-ai-only", savedSip: sipPreview === "saved",
    },
  });
  let attempted = false;
  return async (input: RequestInfo | URL, init?: RequestInit) => {
    const testing = ["validating", "provider-unavailable"].includes(scenario);
    if (!attempted && init?.method === "POST" && String(input).endsWith(testing ? "/credentials/test" : "/credentials") &&
        JSON.parse(String(init.body)).provider === "google") {
      attempted = true;
      if (scenario === "validating") await new Promise(resolve => setTimeout(resolve, 5000));
      if (scenario === "validation-error") return new Response(null, { status: 422 });
      if (scenario === "provider-unavailable") return new Response(null, { status: 503 });
    }
    return directory(input, init);
  };
}

export function TenantSetupFixture({ scenario, theme, sipPreview }: Props) {
  const tenant = useMemo(() => tenantFor(scenario), [scenario]);
  const fetchImpl = useMemo(() => fixture(tenant, scenario, sipPreview), [tenant, scenario, sipPreview]);
  const [retried, setRetried] = useState(false);
  if (!retried && (scenario === "creating-tenant" || scenario === "unavailable")) {
    return <StoryWorkspace path="/getting-started" theme={theme}>
      <OnboardingPage onInstallSamples={() => undefined} onRetry={() => setRetried(true)} state={{
        tenant: scenario === "creating-tenant" ? { status: "creating", name: tenant.name }
          : { status: "unavailable", name: tenant.name, message: "Setup is temporarily unavailable." },
        capabilities: [], providers: [], samples: { status: "blocked", items: [] },
      }} />
    </StoryWorkspace>;
  }
  const path = "/t/" + tenant.key + "/services";
  const category = scenario === "telnyx-credentials" ? "/telephony" :
    ["service-picker", "enter-credentials", "validating", "validation-error", "provider-unavailable"].includes(scenario) ? "/ai" : "";
  return <StoryWorkspace path={path} tenant={tenant} theme={theme}>
    {navigate => <DirectoryRouter path={path + category} onNavigate={navigate}>
      <IntegrationsApp scope={{ kind: "tenant", tenantKey: tenant.key, tenantName: tenant.name }}
        csrfToken="fixture" canEdit canManageMcps fetchImpl={fetchImpl} onNavigate={navigate} />
    </DirectoryRouter>}
  </StoryWorkspace>;
}
