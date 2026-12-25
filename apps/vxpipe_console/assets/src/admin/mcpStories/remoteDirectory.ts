import type { McpRecipe } from "../integrations/listedMcp";
export type RemoteCategory = { id: string; name: string; order: number; integration_count: number };
type RemoteIntegrationInfo = {
  id: string;
  minimum_vxpipe_version?: string;
  maximum_vxpipe_version_exclusive?: string;
  revision: number;
  name: string;
  summary?: string;
  asset_key?: string;
  asset_format?: string;
  category_ids: string[];
  documentation_url?: string;
  setup_url?: string;
  availability: "available" | "preview" | "retired";
  setup_notes?: string;
};
export type RemoteMcpIntegration = RemoteIntegrationInfo & {
  kind: "mcp";
  connection: {
    type: "mcp";
    transport: "streamable_http";
    endpoint: string;
    authentication: McpRecipe;
  };
};
export type RemoteDirectoryFixture = {
  schema_version: 1;
  directory_id: string;
  revision: string;
  categories: RemoteCategory[];
  integrations: RemoteMcpIntegration[];
};
export const remoteCatalog: RemoteDirectoryFixture = {
  schema_version: 1,
  directory_id: "vxpipe-public",
  revision: "2026-10-25.1",
  categories: [
    { id: "calendar", name: "Calendar", order: 10, integration_count: 3 },
    { id: "crm", name: "CRM", order: 20, integration_count: 1 },
    { id: "office", name: "Office suite", order: 30, integration_count: 2 },
  ],
  integrations: [
    {
      id: "calcom", revision: 1, kind: "mcp", minimum_vxpipe_version: "0.1.0", name: "Cal.com", summary: "Availability and bookings", category_ids: ["calendar"], availability: "available",
      documentation_url: "https://cal.com/docs/mcp-server",
      connection: { type: "mcp", transport: "streamable_http", endpoint: "https://mcp.cal.com/mcp", authentication: { type: "oauth2", registration: "discover" } },
    },
    {
      id: "google-calendar", revision: 1, kind: "mcp", minimum_vxpipe_version: "0.1.0", name: "Google Calendar", summary: "Calendars and events", category_ids: ["calendar"], availability: "preview",
      documentation_url: "https://developers.google.com/workspace/calendar/api/guides/configure-mcp-server",
      setup_notes: "Use an OAuth client from your Google Cloud project. Workspace Developer Preview access is required.",
      connection: { type: "mcp", transport: "streamable_http", endpoint: "https://calendarmcp.googleapis.com/mcp/v1", authentication: { type: "oauth2", registration: "preregistered" } },
    },
    {
      id: "google-sheets", revision: 1, kind: "mcp", minimum_vxpipe_version: "0.1.0", name: "Google Sheets", summary: "Spreadsheets and records", category_ids: ["office"], availability: "preview",
      documentation_url: "https://developers.google.com/workspace/sheets/api/guides/configure-mcp-server",
      setup_notes: "Use an OAuth client from your Google Cloud project. Workspace Developer Preview access is required.",
      connection: { type: "mcp", transport: "streamable_http", endpoint: "https://sheetsmcp.googleapis.com/mcp/v1", authentication: { type: "oauth2", registration: "preregistered" } },
    },
    {
      id: "hubspot", revision: 1, kind: "mcp", minimum_vxpipe_version: "0.1.0", name: "HubSpot", summary: "Contacts and customer records", category_ids: ["crm"], availability: "available",
      documentation_url: "https://developers.hubspot.com/docs/apps/developer-platform/build-apps/integrate-with-the-remote-hubspot-mcp-server",
      setup_notes: "Create an MCP connector in HubSpot, then enter its client ID and secret.",
      connection: { type: "mcp", transport: "streamable_http", endpoint: "https://mcp.hubspot.com", authentication: { type: "oauth2", registration: "preregistered" } },
    },
    {
      id: "calendly", revision: 1, kind: "mcp", minimum_vxpipe_version: "0.1.0", name: "Calendly", summary: "Scheduling and meetings", category_ids: ["calendar"], availability: "available",
      documentation_url: "https://developer.calendly.com/docs/mcp/calendly-mcp-server",
      connection: { type: "mcp", transport: "streamable_http", endpoint: "https://mcp.calendly.com", authentication: { type: "oauth2", registration: "dcr" } },
    },
    {
      id: "google-docs", revision: 1, kind: "mcp", minimum_vxpipe_version: "0.1.0", name: "Google Docs", summary: "Documents and content", category_ids: ["office"], availability: "preview",
      documentation_url: "https://developers.google.com/workspace/docs/api/guides/configure-mcp-server",
      setup_notes: "Use an OAuth client from your Google Cloud project. Workspace Developer Preview access is required.",
      connection: { type: "mcp", transport: "streamable_http", endpoint: "https://docsmcp.googleapis.com/mcp/v1", authentication: { type: "oauth2", registration: "preregistered" } },
    },
  ],
};
export const expandedRemoteCatalog: RemoteDirectoryFixture = {
  ...remoteCatalog,
  categories: [...remoteCatalog.categories, { id: "knowledge", name: "Knowledge base", order: 40, integration_count: 1 }],
  integrations: [...remoteCatalog.integrations, {
    id: "example-knowledge", revision: 1, kind: "mcp", minimum_vxpipe_version: "0.1.0", name: "Example knowledge", category_ids: ["knowledge"], availability: "available",
    documentation_url: "https://knowledge.example.test/docs",
    setup_url: "https://knowledge.example.test/setup",
    setup_notes: "Enable MCP access in your workspace before connecting.",
    connection: { type: "mcp", transport: "streamable_http", endpoint: "https://knowledge.example.test/mcp", authentication: { type: "none" } },
  }],
};
