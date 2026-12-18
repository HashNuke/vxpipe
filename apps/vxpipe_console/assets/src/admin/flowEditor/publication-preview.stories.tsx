import { publicationFixture, type PublicationState } from "./publication-fixture";
import { useMemo } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, userEvent, waitFor, within } from "storybook/test";
import { demoTenant } from "../flowFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { EditorTheme } from "./EditorTheme";
import { FlowEditor } from "./flow-editor";
import { storyPhoneNumbers, storyTelnyx } from "./phone-number-fixtures";
import { toolCatalogFixture } from "./toolCatalogFixture";
import { useEditorStoryExit } from "./useEditorStoryExit";
import { withStoryVoiceCatalog } from "./withStoryVoiceCatalog";
import "../admin.css";

type Props = { state: PublicationState; theme: "dark" | "light" };

function PublicationPreview({ state, theme }: Props) {
  const fixture = useMemo(() => publicationFixture(state), [state]);
  const { leaving, links } = useEditorStoryExit(demoTenant.key, theme);
  return leaving ? null : <EditorTheme theme={theme}>
    <FlowEditor key={state} {...fixture} {...links} catalog={modelCatalogFixture} lookups={{
      asteriskAccounts: [], telephonyServices: [storyTelnyx], phoneNumbers: storyPhoneNumbers,
      credentialNames: { google: ["primary"] }, mcpIntegrations: ["calendar"], toolCatalog: toolCatalogFixture,
    }} />
  </EditorTheme>;
}

const meta = {
  title: "Vxpipe/Console/Flow Editor/Publication preview",
  component: PublicationPreview,
  decorators: [withStoryVoiceCatalog],
  parameters: { layout: "fullscreen" },
  args: { state: "unpublished", theme: "dark" },
} satisfies Meta<typeof PublicationPreview>;
export default meta;
type Story = StoryObj<typeof meta>;
export const UnpublishedChanges: Story = {};
export const Published: Story = { args: { state: "published" } };
export const NeverPublished: Story = { args: { state: "draft" } };
export const Light: Story = { args: { theme: "light" } };
export const VersionHistory: Story = { play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body);
  await userEvent.click(body.getByRole("button", { name: "v6 · Unpublished changes" }));
  const dialog = await body.findByRole("dialog", { name: "Version history" });
  await waitFor(() => expect(dialog).toBeVisible());
  await expect(within(dialog).getByText("Unpublished changes")).toBeVisible();
} };

async function editPrompt(canvas: HTMLElement, text: string) {
  const body = within(canvas.ownerDocument.body);
  await userEvent.click(await body.findByText("intake", { selector: "[data-flow-node-title-row] div" }));
  await userEvent.type(await body.findByRole("textbox", { name: "Prompt" }), `{End}${text}`);
  await expect(body.getByText("Unsaved changes")).toBeInTheDocument();
  const close = body.queryByRole("button", { name: "Close" });
  if (close) {
    await userEvent.click(close);
    await waitFor(() => expect(body.queryByRole("dialog")).toBeNull());
  }
}

export const UnsavedEdits: Story = { args: { state: "unsaved" }, play: async ({ canvasElement }) => {
  await editPrompt(canvasElement, " Confirm their preferred appointment time before finishing.");
} };

export const SaveThenPublish: Story = { args: { state: "published" }, play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body);
  for (const text of [" Ask for a callback number.", " Confirm it."]) {
    await editPrompt(canvasElement, text);
    await userEvent.click(await body.findByRole("button", { name: "More actions" }));
    await userEvent.click(await body.findByRole("menuitem", { name: "Save as draft" }));
    const actions = await body.findByRole("button", { name: "More actions" });
    await waitFor(() => expect(actions).toBeEnabled());
    await expect(body.queryByText("Unsaved changes")).toBeNull();
    await expect(body.findByRole("button", { name: "v6 · Unpublished changes" })).resolves.toBeVisible();
  }
  await userEvent.click(body.getByRole("button", { name: "Publish" }));
  await expect(body.findByRole("button", { name: "v7 Published" })).resolves.toBeVisible();
  await expect(body.queryByRole("button", { name: /Unpublished changes/ })).not.toBeInTheDocument();
} };
