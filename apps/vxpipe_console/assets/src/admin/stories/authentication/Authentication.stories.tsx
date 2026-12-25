import type { Meta, StoryObj } from "@storybook/react-vite";
import { userEvent, within } from "storybook/test";
import { accessMeta } from "../accessMeta";

const meta = { ...accessMeta, title: "Vxpipe/Console/Authentication/Sign in", args: { ...accessMeta.args, initialPath: "/auth/login" } } satisfies Meta<typeof accessMeta.component>;
export default meta;
type Story = StoryObj<typeof meta>;

export const Setup: Story = { args: { initialPath: "/auth/setup" } };
export const ProtectedSetup: Story = {
  args: { initialPath: "/auth/setup", setupProof: "fixture-proof", theme: "light" },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await userEvent.click(canvas.getByRole("button", { name: /Continue/ }));
    await userEvent.type(canvas.getByLabelText("Email"), "owner@example.test");
    for (const label of ["Password", "Confirm password"]) {
      await userEvent.type(canvas.getByLabelText(label), "an example passphrase");
    }
    const proof = canvas.getByLabelText("Local setup proof");
    const submit = canvas.getByRole("button", { name: /Create Superadmin account/ });
    await userEvent.type(proof, "incorrect");
    await userEvent.click(submit);
    await canvas.findByText("Your role does not allow this action.");
    await userEvent.clear(proof);
    for (const label of ["Password", "Confirm password"]) {
      await userEvent.type(canvas.getByLabelText(label), "an example passphrase");
    }
    await userEvent.type(proof, "fixture-proof");
    await userEvent.click(submit);
    await canvas.findByRole("heading", { name: /Installation/ });
  },
};
export const SuperadminStep: Story = { args: { initialPath: "/auth/setup" }, play: async ({ canvasElement }) => {
  await userEvent.click(within(canvasElement).getByRole("button", { name: /Continue/ }));
} };
export const SetupSaveFailure: Story = { args: { initialPath: "/auth/setup", saveBehavior: "failure" } };
export const SetupSaving: Story = { args: { initialPath: "/auth/setup", saveBehavior: "pending" } };
export const SetupLight: Story = { args: { initialPath: "/auth/setup", theme: "light" } };
export const Login: Story = { args: { initialPath: "/auth/login" } };
export const Recovery: Story = { args: { initialPath: "/auth/recover" } };
