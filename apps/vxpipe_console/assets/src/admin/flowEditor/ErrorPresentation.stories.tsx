import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, userEvent, waitFor, within } from "storybook/test";
import type { ActionResult } from "./errorPresentation";
import type { SourceDocument } from "./types";
import editor from "./flow_editor.stories";
import { pageSnapshot } from "./page-fixtures";
import { agent } from "./edits";
import "../admin.css";

const initial = pageSnapshot("default").document;
agent(initial.flowDefinition, "intake").tools = { slots: { type: "mcp", integration: "calendar", tool: "find_slots" } };
const invalid = structuredClone(initial);
if (invalid.flowDefinition.participants.intake?.type === "agent") invalid.flowDefinition.participants.intake.prompt = "";
invalid.flowDefinition.limits = { max_duration_ms: -1 };
const promptResult: ActionResult = { status: 422, error: { code: "invalid_flow", path: ["participants", "intake", "prompt"], reason: "is required" } };
const toolResult: ActionResult = { status: 422, error: { code: "invalid_flow", path: ["participants", "intake", "tools", "slots", "tool"], reason: "This tool is not available from the integration." } };
type Props = { theme: "light" | "dark"; initial: SourceDocument; result?: ActionResult; drawer?: boolean; sourceOpen?: boolean; reveal?: boolean };

function ErrorPresentationStory({ theme, initial, result }: Props) {
  return <editor.component theme={theme} scenario="default" initialDocument={initial} firstOutcome={result} />;
}

const meta = {
  title: "Vxpipe/Console/Flow Editor/components/Error presentation",
  component: ErrorPresentationStory,
  parameters: editor.parameters,
  decorators: editor.decorators,
  args: { theme: "dark", initial },
  play: async ({ canvasElement, args }) => {
    const body = within(canvasElement.ownerDocument.body);
    if (args.drawer) {
      await userEvent.click(await body.findByRole("button", { name: "2 issues" }));
      await body.findByRole("dialog", { name: "Flow issues" });
    } else if (args.sourceOpen || args.result) {
      await userEvent.click(await body.findByRole("button", { name: "More actions" }));
      await userEvent.click(await body.findByRole("menuitem", { name: args.sourceOpen ? "JSON editor" : "Save as draft" }));
      if (args.sourceOpen) {
        await body.findByRole("textbox", { name: "Flow JSON" });
      } else {
        await body.findByRole("alert", { name: "Notification" });
        if (args.reveal) {
          await body.findByRole("button", { name: "More actions" });
          await userEvent.click(await body.findByRole("button", { name: "Show" }));
        }
      }
    } else {
      await userEvent.click(await body.findByText("intake", { selector: "[data-flow-node-title-row] div" }));
      await expect(body.findByRole("textbox", { name: "Prompt" })).resolves.toHaveAttribute("aria-invalid", "true");
    }
  },
} satisfies Meta<typeof ErrorPresentationStory>;
export default meta;
type Story = StoryObj<typeof meta>;
export const FieldErrors: Story = { args: { initial: invalid } };
export const IssuesList: Story = { args: { initial: invalid, drawer: true } };
export const BackendError: Story = { args: { result: promptResult, reveal: true }, play: async context => {
  await meta.play(context);
  const body = within(context.canvasElement.ownerDocument.body);
  await waitFor(() => expect(body.getByRole("textbox", { name: "Prompt" })).toHaveFocus());
} };
export const UnmappedBackendError: Story = { args: { result: { status: 422, error: { code: "invalid_flow", path: ["future_policy"], reason: "A new server policy requires review." } } } };
export const ToolFieldError: Story = { args: { result: toolResult, reveal: true } };
export const SourceJson: Story = { args: { sourceOpen: true } };
export const ServicesRecovery: Story = { args: { result: { status: 422, error: { code: "provider_credential_unavailable", path: ["defaults", "capabilities", "model_inference"] } } } };
export const ReloadRecovery: Story = { args: { result: { status: 409, error: { code: "revision_conflict" } } } };
export const RetryRecovery: Story = { args: { result: { status: 503, error: { code: "flow_authoring_unavailable" } } } };
