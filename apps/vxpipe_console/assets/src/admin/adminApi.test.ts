import { expect, test } from "vitest";

import {
  parseCallPage,
  parseCallDirectoryItem,
  parseCreatedCredential,
  parseFlowPage,
  parseDemoTenant,
  parseInstalledSamples,
  parseServiceDirectory,
  parseTenantPage,
} from "./adminApi";

test("validates the DemoTenant setup response", () => {
  expect(
    parseDemoTenant({
      tenant: {
        key: "DEMOabcdefgh1234",
        name: "DemoTenant",
        created_at: "2026-09-18T05:00:00Z",
      },
    }),
  ).toEqual({
    key: "DEMOabcdefgh1234",
    name: "DemoTenant",
    createdAt: "2026-09-18T05:00:00Z",
  });

  expect(() =>
    parseDemoTenant({ tenant: { key: "", name: "DemoTenant" } }),
  ).toThrow("Invalid demo tenant response");
});

test("validates sample installation results without accepting backend reasons", () => {
  expect(
    parseInstalledSamples({
      samples: [
        {
          id: "sample-voice-conversation",
          name: "Voice conversation",
          status: "installed",
          revision: 1,
        },
        {
          id: "sample-human-handoff",
          name: "Human handoff",
          status: "conflict",
        },
      ],
    }),
  ).toEqual([
    { id: "sample-voice-conversation", name: "Voice conversation", status: "installed" },
    { id: "sample-human-handoff", name: "Human handoff", status: "failed" },
  ]);

  expect(() =>
    parseInstalledSamples({
      samples: [
        {
          id: "sample-human-handoff",
          name: "Human handoff",
          status: "failed",
          reason: "must-not-render",
        },
      ],
    }),
  ).toThrow("Invalid sample installation response");
});

test("validates and maps the tenant directory response", () => {
  expect(
    parseTenantPage({
      items: [
        {
          tenant_key: "AAAAAAAAAAAAAAAA",
          name: "Example tenant",
          created_at: "2026-09-17T01:00:00Z",
        },
      ],
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    }),
  ).toEqual({
    tenants: [
      {
        key: "AAAAAAAAAAAAAAAA",
        name: "Example tenant",
        createdAt: "2026-09-17T01:00:00Z",
      },
    ],
    pagination: { page: 1, pageSize: 25, total: 1, totalPages: 1 },
  });
});

test("rejects malformed tenant data instead of rendering a partial response", () => {
  expect(() =>
    parseTenantPage({
      items: [
        { tenant_key: "AAAAAAAAAAAAAAAA", name: 42, created_at: "not-a-date" },
      ],
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    }),
  ).toThrow("Invalid tenant directory response");
});

test("rejects pagination metadata that contradicts the returned page", () => {
  for (const response of [
    {
      items: [],
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    },
    {
      items: [],
      pagination: { page: 1, page_size: 25, total: 0, total_pages: 1 },
    },
    {
      items: [],
      pagination: { page: 2, page_size: 25, total: 0, total_pages: 0 },
    },
    {
      items: [
        {
          tenant_key: "AAAAAAAAAAAAAAAA",
          name: "Only one tenant",
          created_at: "2026-09-17T01:00:00Z",
        },
      ],
      pagination: { page: 1, page_size: 25, total: 30, total_pages: 2 },
    },
  ]) {
    expect(() => parseTenantPage(response)).toThrow(
      "Invalid tenant directory response",
    );
  }
});

test("validates and maps a tenant flow page", () => {
  expect(
    parseFlowPage({
      tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant", timezone: "Asia/Kolkata" },
      flows: [
        {
          id: "delivery-rescheduling",
          name: "Delivery rescheduling",
          latest_revision: 4,
          published_revision: 3,
          call_count: 5,
          updated_at: "2026-09-17T03:00:00Z",
        },
      ],
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    }),
  ).toEqual({
    tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant", timezone: "Asia/Kolkata" },
    flows: [
      {
        id: "delivery-rescheduling",
        name: "Delivery rescheduling",
        latestRevision: 4,
        publishedRevision: 3,
        callCount: 5,
        updatedAt: "2026-09-17T03:00:00Z",
      },
    ],
    pagination: { page: 1, pageSize: 25, total: 1, totalPages: 1 },
  });
});

test("rejects malformed flow summaries and contradictory flow pages", () => {
  expect(() =>
    parseFlowPage({
      tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant" },
      flows: [],
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    }),
  ).toThrow("Invalid flow directory response");

  expect(() =>
    parseFlowPage({
      tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant" },
      flows: [
        {
          id: "delivery-rescheduling",
          name: "Delivery rescheduling",
          latest_revision: 3,
          published_revision: 4,
          call_count: 5,
          updated_at: "not-a-date",
        },
      ],
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    }),
  ).toThrow("Invalid flow directory response");
});

test("validates and maps a filtered tenant call page", () => {
  expect(
    parseCallPage({
      tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant", timezone: "America/New_York" },
      flows: [
        { id: "delivery-rescheduling", name: "Delivery rescheduling" },
      ],
      flows_truncated: false,
      selected_flow_id: "delivery-rescheduling",
      calls: [
        {
          id: "018f27cb-6f87-7d1c-a61f-8873cb667342",
          flow_id: "delivery-rescheduling",
          flow_name: "Delivery rescheduling",
          flow_revision: 3,
          state: "ongoing",
          direction: "incoming",
          phone_number: "+15550001001",
          created_at: "2026-09-17T02:20:00Z",
        },
      ],
      pagination: { page: 2, page_size: 25, total: 26, total_pages: 2 },
    }),
  ).toEqual({
    tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant", timezone: "America/New_York" },
    flows: [
      { id: "delivery-rescheduling", name: "Delivery rescheduling" },
    ],
    flowsTruncated: false,
    selectedFlowId: "delivery-rescheduling",
    calls: [
      {
        id: "018f27cb-6f87-7d1c-a61f-8873cb667342",
        flowId: "delivery-rescheduling",
        flowName: "Delivery rescheduling",
        flowRevision: 3,
        state: "ongoing",
        direction: "incoming",
        phoneNumber: "+15550001001",
        createdAt: "2026-09-17T02:20:00Z",
      },
    ],
    pagination: { page: 2, pageSize: 25, total: 26, totalPages: 2 },
  });
});

test("rejects malformed calls, unknown selected flows, and contradictory call pages", () => {
  const base = {
    tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant" },
    flows: [
      { id: "delivery-rescheduling", name: "Delivery rescheduling" },
    ],
    flows_truncated: false,
    selected_flow_id: "delivery-rescheduling",
    calls: [],
    pagination: { page: 1, page_size: 25, total: 0, total_pages: 0 },
  };

  expect(() =>
    parseCallPage({ ...base, selected_flow_id: "missing-flow" }),
  ).toThrow("Invalid call directory response");

  expect(() =>
    parseCallPage({
      ...base,
      calls: [{ id: "call", state: "invented" }],
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    }),
  ).toThrow("Invalid call directory response");

  expect(() =>
    parseCallPage({
      ...base,
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    }),
  ).toThrow("Invalid call directory response");

  expect(() =>
    parseCallPage({
      ...base,
      calls: [
        {
          id: "call",
          flow_id: "other-flow",
          flow_name: "Other flow",
          flow_revision: 1,
          state: "ended",
          created_at: "2026-09-17T02:20:00Z",
        },
      ],
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    }),
  ).toThrow("Invalid call directory response");

  expect(() =>
    parseCallPage({ ...base, flows_truncated: "yes" }),
  ).toThrow("Invalid call directory response");
});

test("validates and projects metadata-only service inventory", () => {
  expect(
    parseServiceDirectory({
      tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant", timezone: "Asia/Kolkata" },
      truncated: false,
      credentials: [
        {
          id: "credential-google",
          provider: "google",
          name: "primary",
          auth_kind: "api_key",
          status: "active",
          credential_preview: [
            { label: "API key", format: "last_four", last_four: "8c4a" },
          ],
          last_validated_at: "2026-09-17T01:55:00Z",
          created_at: "2026-09-17T02:00:00Z",
          updated_at: "2026-09-17T02:00:00Z",
        },
        {
          id: "credential-telnyx",
          provider: "telnyx",
          name: "voice",
          auth_kind: "api_key",
          status: "active",
          credential_preview: [
            { label: "API key", format: "last_four", last_four: "7f2b" },
          ],
          last_validated_at: null,
          created_at: "2026-09-17T02:01:00Z",
          updated_at: "2026-09-17T02:01:00Z",
        },
      ],
      telephony_services: [
        {
          id: "service-support",
          name: "support",
          provider: "telnyx",
          provider_connection_id: "connection-primary",
          credential_id: "credential-telnyx",
          outbound_number: "+14155550100",
        },
      ],
    }),
  ).toEqual({
    tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant", timezone: "Asia/Kolkata" },
    truncated: false,
    services: [
      {
        id: "credential-google",
        credentialId: "credential-google",
        name: "Google AI Studio",
        provider: "google",
        credentialName: "primary",
        credentialPreview: [
          { label: "API key", format: "last_four", lastFour: "8c4a" },
        ],
        lastValidatedAt: "2026-09-17T01:55:00Z",
        updatedAt: "2026-09-17T02:00:00Z",
      },
      {
        id: "credential-telnyx",
        credentialId: "credential-telnyx",
        name: "Telnyx",
        provider: "telnyx",
        credentialName: "voice",
        credentialPreview: [
          { label: "API key", format: "last_four", lastFour: "7f2b" },
        ],
        lastValidatedAt: null,
        updatedAt: "2026-09-17T02:01:00Z",
      },
    ],
  });
});

test("keeps credential update time when inventory is partial", () => {
  const result = parseServiceDirectory({
    tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant" },
    truncated: true,
    credentials: [
      {
        id: "credential-telnyx",
        provider: "telnyx",
        name: "voice",
        auth_kind: "api_key",
        status: "active",
        credential_preview: [{ label: "API key", format: "masked" }],
        last_validated_at: "2026-09-17T01:55:00Z",
        created_at: "2026-09-17T02:01:00Z",
        updated_at: "2026-09-17T02:01:00Z",
      },
    ],
    telephony_services: [],
  });

  expect(result.services[0]?.updatedAt).toBe("2026-09-17T02:01:00Z");
});

test("rejects service responses containing malformed, cross-linked, or secret data", () => {
  const valid = {
    tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant" },
    truncated: false,
    credentials: [
      {
        id: "credential-google",
        provider: "google",
        name: "primary",
        auth_kind: "api_key",
        status: "active",
        created_at: "2026-09-17T02:00:00Z",
        updated_at: "2026-09-17T02:00:00Z",
      },
    ],
    telephony_services: [],
  };

  expect(() =>
    parseServiceDirectory({
      ...valid,
      credentials: [{ ...valid.credentials[0], api_key: "must-not-render" }],
    }),
  ).toThrow("Invalid service directory response");

  expect(() =>
    parseServiceDirectory({
      ...valid,
      telephony_services: [
        {
          id: "service-support",
          name: "support",
          provider: "telnyx",
          provider_connection_id: "connection-primary",
          credential_id: "missing-credential",
          outbound_number: null,
        },
      ],
    }),
  ).toThrow("Invalid service directory response");
});

test("maps a created credential response without accepting private response fields", () => {
  const response = {
    credential: {
      id: "credential-deepgram",
      provider: "deepgram",
      name: "realtime",
      auth_kind: "api_key",
      status: "active",
      credential_preview: [
        { label: "API key", format: "last_four", last_four: "8c4a" },
      ],
      last_validated_at: "2026-09-17T01:55:00Z",
      created_at: "2026-09-17T02:00:00Z",
      updated_at: "2026-09-17T02:00:00Z",
    },
  };

  expect(parseCreatedCredential(response)).toEqual({
    id: "credential-deepgram",
    credentialId: "credential-deepgram",
    name: "Deepgram",
    provider: "deepgram",
    credentialName: "realtime",
    credentialPreview: [
      { label: "API key", format: "last_four", lastFour: "8c4a" },
    ],
    lastValidatedAt: "2026-09-17T01:55:00Z",
    updatedAt: "2026-09-17T02:00:00Z",
  });

  expect(() =>
    parseCreatedCredential({
      credential: { ...response.credential, api_key: "must-not-render" },
    }),
  ).toThrow("Invalid credential response");
});

for (const [provider, name] of [["rime", "Rime"], ["cartesia", "Cartesia"], ["elevenlabs", "ElevenLabs"], ["morse_code_api", "MorseCode API"]] as const) {
test(`keeps saved ${name} credentials readable in the tenant service inventory`, () => {
  const directory = parseServiceDirectory({
    tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant" },
    truncated: false,
    credentials: [{
      id: "credential-rime",
      provider,
      name: "rime",
      auth_kind: "api_key",
      status: "active",
      credential_preview: [],
      last_validated_at: null,
      created_at: "2026-09-17T02:00:00Z",
      updated_at: "2026-09-17T02:00:00Z",
    }],
    telephony_services: [],
  });

  expect(directory.services).toEqual([
    expect.objectContaining({ provider, name }),
  ]);
});
}


test("maps finalized call duration and rejects malformed duration values", () => {
  const call = {
    id: "call", flow_id: "flow", flow_name: "Intake", flow_revision: 14,
    state: "ended", direction: "incoming", phone_number: "+15550001001",
    created_at: "2026-09-17T02:20:00Z",
  };
  expect(parseCallDirectoryItem({ ...call, duration_ms: 724000 }).durationMs).toBe(724000);
  expect(parseCallDirectoryItem({ ...call, duration_ms: null }).durationMs).toBeNull();
  for (const duration_ms of [-1, 1.5, "1000", Infinity]) {
    expect(() => parseCallDirectoryItem({ ...call, duration_ms })).toThrow();
  }
});

test("keeps legacy call rows without direction or number as unknown", () => {
  expect(
    parseCallDirectoryItem({
      id: "legacy-call",
      flow_id: "flow",
      flow_name: "Intake",
      flow_revision: 1,
      state: "ended",
      created_at: "2026-09-17T02:20:00Z",
    }),
  ).toEqual({
    id: "legacy-call",
    flowId: "flow",
    flowName: "Intake",
    flowRevision: 1,
    state: "ended",
    direction: "unknown",
    phoneNumber: null,
    createdAt: "2026-09-17T02:20:00Z",
  });

  expect(() =>
    parseCallDirectoryItem({
      id: "legacy-call",
      flow_id: "flow",
      flow_name: "Intake",
      flow_revision: 1,
      state: "ended",
      direction: "incoming",
      created_at: "2026-09-17T02:20:00Z",
    }),
  ).toThrow("Invalid call directory response");

  expect(() =>
    parseCallDirectoryItem({
      id: "legacy-call",
      flow_id: "flow",
      flow_name: "Intake",
      flow_revision: 1,
      state: "ended",
      created_at: "2026-09-17T02:20:00Z",
      extra: "reject-me",
    }),
  ).toThrow("Invalid call directory response");
});

test("defaults a missing tenant timezone to UTC and parses fallback call rows", () => {
  expect(
    parseCallPage({
      tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant" },
      flows: [{ id: "delivery-rescheduling", name: "Delivery rescheduling" }],
      flows_truncated: false,
      selected_flow_id: null,
      calls: [
        {
          id: "web-call",
          flow_id: "delivery-rescheduling",
          flow_name: "Delivery rescheduling",
          flow_revision: 1,
          state: "ended",
          direction: "web",
          phone_number: null,
          created_at: "2026-09-17T02:20:00Z",
        },
        {
          id: "legacy-call",
          flow_id: "delivery-rescheduling",
          flow_name: null,
          flow_revision: 1,
          state: "ongoing",
          direction: "unknown",
          phone_number: null,
          created_at: "2026-09-17T02:20:00Z",
          duration_ms: null,
        },
      ],
      pagination: { page: 1, page_size: 25, total: 2, total_pages: 1 },
    }),
  ).toEqual({
    tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant", timezone: "UTC" },
    flows: [{ id: "delivery-rescheduling", name: "Delivery rescheduling" }],
    flowsTruncated: false,
    selectedFlowId: null,
    calls: [
      {
        id: "web-call",
        flowId: "delivery-rescheduling",
        flowName: "Delivery rescheduling",
        flowRevision: 1,
        state: "ended",
        direction: "web",
        phoneNumber: null,
        createdAt: "2026-09-17T02:20:00Z",
      },
      {
        id: "legacy-call",
        flowId: "delivery-rescheduling",
        flowName: null,
        flowRevision: 1,
        state: "ongoing",
        direction: "unknown",
        phoneNumber: null,
        createdAt: "2026-09-17T02:20:00Z",
        durationMs: null,
      },
    ],
    pagination: { page: 1, pageSize: 25, total: 2, totalPages: 1 },
  });

  expect(() =>
    parseCallPage({
      tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant", timezone: "UTC" },
      flows: [{ id: "delivery-rescheduling", name: "Delivery rescheduling" }],
      flows_truncated: false,
      selected_flow_id: null,
      calls: [
        {
          id: "bad-direction",
          flow_id: "delivery-rescheduling",
          flow_name: "Delivery rescheduling",
          flow_revision: 1,
          state: "ended",
          direction: "sideways",
          phone_number: null,
          created_at: "2026-09-17T02:20:00Z",
        },
      ],
      pagination: { page: 1, page_size: 25, total: 1, total_pages: 1 },
    }),
  ).toThrow("Invalid call directory response");
});

test("preserves a pinned SIP account label and extension in a call row",()=>{
  const call={id:"call",flow_id:"flow",flow_name:"Intake",flow_revision:2,state:"ended",direction:"incoming",phone_number:"1001",created_at:"2026-09-17T02:20:00Z",
    local_account_name:"Library",local_extension:"2001"};
  expect(parseCallDirectoryItem(call)).toMatchObject({localAccountName:"Library",localExtension:"2001"});
  expect(()=>parseCallDirectoryItem({...call,local_extension:"sip:raw"})).toThrow();
});
