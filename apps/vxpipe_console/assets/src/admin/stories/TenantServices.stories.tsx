import { expect, userEvent, within } from "storybook/test";
import { NavigationJourney } from "../navigation/NavigationJourney";
import { tenants } from "../authentication/fixtures";
const tenant = `/t/${tenants[0].key}`;
import type { Meta, StoryObj } from "@storybook/react-vite";
import { setupMeta } from "./setupMeta";

const meta = { ...setupMeta,
  play: async ({ canvasElement, args }) => {
    const body = within(canvasElement.ownerDocument.body);
    const scenario = args.scenario;
    const google = ["validating", "validation-error", "provider-unavailable"].includes(scenario);
    const override = scenario === "tenant-override";
    if (scenario === "rime") {
      await userEvent.click(await body.findByRole("button", { name: "Edit Rime" }));
      return;
    }
    if (scenario.startsWith("telnyx-")) {
      const name = scenario === "telnyx-credentials" ? "Connect Telnyx" : "Edit Telnyx";
      await userEvent.click(await body.findByRole("button", { name }));
      if (scenario === "telnyx-credentials-override") await userEvent.click(await body.findByRole("button", { name: "Override credentials" }));
      if (scenario === "telnyx-inherited-empty") {
        await userEvent.click(await body.findByRole("button", { name: "Override voice application" }));
        await userEvent.click(body.getByRole("button", { name: "Save" }));
      }
      return;
    }
    if (!google && !override && scenario !== "enter-credentials") return;
    await userEvent.click(await body.findByRole("button", { name: google ? "Connect Google AI Studio" : override ? "Edit Deepgram" : "Connect Deepgram" }));
    if (scenario === "enter-credentials") return;
    if (override) await userEvent.click(await body.findByRole("button", { name: "Override" }));
    if (override) return;
    await userEvent.type(await body.findByLabelText("API key"), "example");
    await userEvent.click(body.getByRole("button", { name: scenario === "validation-error" ? "Save" : "Test credentials" }));
  },
  title: "Vxpipe/Console/Services/Tenant services" } satisfies Meta<typeof setupMeta.component>;
export default meta;
type Story = StoryObj<typeof meta>;

export const ChooseServices: Story = {};
export const CreatingTenant: Story = { args: { scenario: "creating-tenant" } };
export const EnterCredentials: Story = {
  args: { scenario: "enter-credentials" },
};
export const Validating: Story = { args: { scenario: "validating" } };
export const ValidationError: Story = {
  args: { scenario: "validation-error" },
};
export const ProviderUnavailable: Story = {
  args: { scenario: "provider-unavailable" },
};
export const SpeechConnected: Story = {
  args: { scenario: "speech-connected" },
};
export const ReadyForSamples: Story = {
  name: "Voice services ready",
  args: { scenario: "voice-ready" },
};
export const MultipleProviders: Story = {
  args: { scenario: "multiple-providers" },
};
export const Rime: Story = { args: { scenario: "rime" } };
export const Unavailable: Story = { args: { scenario: "unavailable" } };
export const RenamedTenant: Story = { args: { scenario: "renamed-tenant" } };
export const TelnyxCredentials: Story = {
  args: { scenario: "telnyx-credentials" },
};
export const NewTenantSetup: Story = { args: { scenario: "new-tenant-setup" } };
export const ServicePicker: Story = { args: { scenario: "service-picker" } };
export const TelnyxAiOnly: Story = { args: { scenario: "telnyx-ai-only" } };
export const TelnyxConnected: Story = {
  args: { scenario: "telnyx-connected" },
};
export const TelnyxInheritedCredentials: Story = { args: { scenario: "telnyx-inherited" } };
export const TelnyxApplicationRequired: Story = { args: { scenario: "telnyx-inherited-empty" } };
export const TelnyxApplicationOverride: Story = { args: { scenario: "telnyx-application-override" } };
export const TelnyxCredentialsOverride: Story = { args: { scenario: "telnyx-credentials-override" } };
export const TelnyxTenantCredentials: Story = { args: { scenario: "telnyx-override" } };

const openSip: Story["play"] = async ({ canvasElement, args }) => {
  const body = within(canvasElement.ownerDocument.body);
  await userEvent.click(await body.findByRole("button", { name: "Edit Telnyx" }));
  await userEvent.click(await body.findByRole("tab", { name: "SIP credentials" }));
  if (args.sipPreview === "add") {
    await userEvent.click(await body.findByRole("button", { name: "Add credentials" }));
    await expect(await body.findByRole("heading", { name: "Add SIP credentials" })).toBeVisible();
  } else if (args.sipPreview === "empty") {
    await expect(await body.findByText(/No SIP logins yet/)).toBeVisible();
  } else {
    await expect(await body.findByRole("button", { name: "Remove demoSupport" })).toBeDisabled();
  }
};

export const TelnyxSipCredentials: Story = {
  play: openSip,
  name: "Telnyx SIP credentials",
  args: { scenario: "telnyx-override", sipPreview: "saved" },
};
export const TelnyxSipEmpty: Story = {
  play: openSip,
  name: "Telnyx SIP empty",
  args: { scenario: "telnyx-override", sipPreview: "empty" },
};
export const TelnyxSipAdd: Story = {
  play: openSip,
  name: "Telnyx SIP add",
  args: { scenario: "telnyx-override", sipPreview: "add" },
};
export const TelnyxSipMobile: Story = {
  play: openSip,
  name: "Telnyx SIP mobile",
  args: { scenario: "telnyx-override", sipPreview: "saved", theme: "light" },
  globals: { viewport: { value: "390px-844px", isRotated: false } },
};
export const TelnyxInheritedLight: Story = { args: { scenario: "telnyx-inherited", theme: "light" } };
export const TelnyxInheritedMobile: Story = {
  args: { scenario: "telnyx-inherited" },
  globals: { viewport: { value: "390px-844px", isRotated: false } },
};
export const InheritedServices: Story = {
  args: { scenario: "inherited-services" },
};
export const TenantOverride: Story = { args: { scenario: "tenant-override" } };
export const TenantOverrideError: Story = {
  args: { scenario: "tenant-override-error" },
};
export const Light: Story = { args: { theme: "light" } };
export const Narrow: Story = {
  globals: { viewport: { value: "390px-844px", isRotated: false } },
};
export const ReadOnlyServicesAndCredentials: Story = { play: async () => {}, render: args => <NavigationJourney theme={args.theme} {...{ persona: "service-reader", initialPath: `${tenant}/services/ai` }} /> };
export const ReadOnlyTenantServices: Story = { play: async () => {}, render: args => <NavigationJourney theme={args.theme} {...{ persona: "service-reader", initialPath: `${tenant}/services` }} /> };
