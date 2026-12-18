import type { Meta, StoryObj } from "@storybook/react-vite";
import { useMemo } from "react";
import { MemoryRouter } from "react-router";
import { IntegrationsApp } from "../../IntegrationsApp";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { TelephonyApplication } from "../telephonyApplicationsApi";

const tenant = { key: "Acme123456789012", name: "Acme" };

function fixture(settingsDelay: number, credentialWriter: boolean) {
  let application: TelephonyApplication = {
    id: "5eef6e68-11aa-434a-9a99-abc123def456", name: "support",
    provider_connection_id: credentialWriter ? "acme-app" : null, outbound_number: null, published_routes: [],
  };
  const credential = {
    provider: "telnyx", name: "telnyx", status: "connected", platform_available: true,
    ...(credentialWriter ? {
      source: "tenant", credential_id: "fixture-telnyx", can_edit: true,
      saved_fields: ["api_key", "public_key"], secret_hints: { api_key: "4f2a" },
      last_validated_at: new Date(Date.now() - 2 * 86_400_000).toISOString(),
    } : {
      source: "platform", credential_id: null, can_edit: false,
      saved_fields: [], secret_hints: {}, last_validated_at: null,
    }),
    settings: {},
  };
  return async (input: RequestInfo | URL, init?: RequestInit) => {
    const path = new URL(String(input), "https://console.example.test").pathname;
    if (path.endsWith("/credentials/fixture-telnyx/test")) return Response.json({ status: "valid" });
    if (path.endsWith("/categories")) return Response.json({ categories: [] });
    if (path.endsWith("/telnyx-connection")) {
      if (!init?.method && settingsDelay) await new Promise(resolve => setTimeout(resolve, settingsDelay));
      if (init?.method === "PATCH") {
        const changes = JSON.parse(String(init.body));
        application = { ...application, provider_connection_id: changes.application_id };
      }
      return Response.json({ platform_application_id: "shared-app", credential, applications: [application],
        webhook_urls: { platform: "https://calls.example.test/webhooks/platform/telnyx",
          tenant: `https://calls.example.test/webhooks/tenants/${tenant.key}/telnyx` } });
    }
    if (path.endsWith("/service-bindings")) return Response.json({ tenant, bindings: [credential],
      model_catalog: modelCatalogFixture, provider_capabilities: { telnyx: ["credential", "telephony"] } });
    return Response.json({ tenant, installation_version: "0.1.0", directory_status: "local", page: null,
      connections: [credential], mcp_connections: [], fallback_items: [], local_items: [{
        id: "provider-telnyx", kind: "provider", name: "Telnyx", connection: { provider_id: "telnyx" },
        capabilities: ["telephony"], can_connect: false, connections: [credential],
      }] });
  };
}

function Preview({ telephony = false, readOnly = false, settingsDelay = 0, credentialWriter = false }: {
  telephony?: boolean; readOnly?: boolean; settingsDelay?: number; credentialWriter?: boolean;
}) {
  const fetchImpl = useMemo(() => fixture(settingsDelay, credentialWriter), [settingsDelay, credentialWriter]);
  return <MemoryRouter initialEntries={[`/t/${tenant.key}/services${telephony ? "/telephony" : ""}`]}>
    <IntegrationsApp scope={{ kind: "tenant", tenantKey: tenant.key, tenantName: tenant.name }}
      csrfToken="fixture" fetchImpl={fetchImpl} canEdit={credentialWriter} canEditApplications={!readOnly} onNavigate={() => undefined} />
  </MemoryRouter>;
}

const meta = {
  title: "Vxpipe/Console/Integrations/Telnyx permissions", component: Preview,
  parameters: { layout: "fullscreen", docs: { description: { component:
    "Production Telnyx components with in-memory saves and application-only permissions. No provider calls or stored credentials." } } },
} satisfies Meta<typeof Preview>;
export default meta;
type Story = StoryObj<typeof meta>;
export const ApplicationWriter: Story = {};
export const TelephonyCategory: Story = { args: { telephony: true } };
export const ReadOnly: Story = { args: { readOnly: true } };

export const SlowConnection: Story = { args: { telephony: true, settingsDelay: 3000 } };

export const SavedCredentials: Story = { args: { credentialWriter: true } };
