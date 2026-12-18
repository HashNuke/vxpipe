import type { Preview } from "@storybook/react-vite";
import "../apps/vxpipe_console/assets/src/fonts.css";
import "../packages/react/src/styles.css";
import "../apps/vxpipe_console/assets/src/admin/admin.css";

const preview: Preview = {
  parameters: {
    layout: "fullscreen",
    options: {
      storySort: {
        order: [
          "Vxpipe",
          [
            "React",
            "Console",
            [
              "shared",
              "Authentication",
              ["Sign in", "MCP authorization"],
              "Tenants",
              ["Directory", "My tenants", "Create tenant", "Getting started"],
              "Dashboard",
              "Calls",
              ["Calls", "History", "Guardrails", "SIP calls"],
              "Flows",
              "Flow Editor",
              ["Page", "Publication preview", "Voice catalog API", "components"],
              "Integrations",
              ["Tenant inventory", "Tenant setup", "Connections", "SIP accounts", "MCP integrations", "*", "components"],
              "Tenant Settings",
              "API Keys",
              "Roles",
              ["Roles", "components"],
              "Users",
              ["Users", "Management journey", "components"],
              "Platform Integrations",
              ["Directory", "Native inventory", "Directory recovery", "components"],
              "Installation",
              "Your Account",
              ["Profile", "Connections"],
            ],
          ],
        ],
      },
    },
  },
};

export default preview;
