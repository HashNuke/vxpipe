import type { Decorator } from "@storybook/react-vite";
import { AdminShell } from "../AdminShell";
import "../admin.css";

export const withConnectionTheme: Decorator = (Story, { args }) => (
  <AdminShell theme={args.theme === "dark" ? "dark" : "light"} showHeader={false}>
    <Story />
  </AdminShell>
);
