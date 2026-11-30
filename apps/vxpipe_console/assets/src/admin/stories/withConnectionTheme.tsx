import type { Decorator } from "@storybook/react-vite";
import { AdminShell } from "../AdminShell";
import "../admin.css";

export const withConnectionTheme: Decorator = (Story) => (
  <AdminShell theme="light" showHeader={false}>
    <Story />
  </AdminShell>
);
