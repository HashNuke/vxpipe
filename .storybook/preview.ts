import type { Preview } from "@storybook/react-vite";
import "../apps/vxpipe_console/assets/src/fonts.css";
import "../packages/react/src/styles.css";
import "../packages/react/stories/prototype.css";
import "../apps/vxpipe_console/assets/src/sample-pages.css";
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
              "Tenants",
              ["components", "Directory", "My tenants", "Dashboard", "Create tenant", "Getting started", "Setup overview"],
              "Calls",
              ["components", "Calls", "History"],
              "Flows",
              ["components", "Flows", "Sample flows"],
              "Services",
              ["components", "Tenant services", "Platform services", "Tenant inventory"],
              "API Keys",
              "Users",
              ["components", "Users", "Management journey"],
              "Roles",
              ["components", "Roles"],
              "My account",
              "Authentication",
              "Samples",
              "Flow editor",
            ],
          ],
        ],
      },
    },
  },
};

export default preview;
