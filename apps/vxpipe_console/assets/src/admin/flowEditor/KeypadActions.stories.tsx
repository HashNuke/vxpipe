import { useRef, useState } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, userEvent, within } from "storybook/test";
import { Bot } from "lucide-react";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "../components/ui/tabs";
import { EditorTheme } from "./EditorTheme";
import { editorStoryFixture } from "./editorFixtures";
import { SectionPermissionMatrix } from "./section-permission-matrix";
import { KeypadSection } from "./keypad-section";
import { KeypadActionModal } from "./keypad-action-modal";
import { keypadKeys, type KeypadActions, type KeypadKey } from "./keypad-actions";
import type { AgentParticipant, SourceDocument } from "./types";
import "../admin.css";

const populated: KeypadActions = {
  "6": { type: "transfer", participant: "billing" },
  "1": { type: "variable", section: "service_request", path: ["callback_requested"] },
  "*": { type: "variable", section: "service_request", path: ["address", "verified"] },
  "#": { type: "transfer", participant: "specialist" },
};
const invalid: KeypadActions = {
  "1": { type: "variable", section: "account", path: ["verified"] },
  "2": { type: "variable", section: "service_request", path: ["deleted"] },
  "3": { type: "variable", section: "service_request", path: ["reference"] },
  "6": { type: "transfer", participant: "dispatch" },
  "7": { type: "transfer", participant: "removed" },
};

type State = "empty" | "populated" | "invalid" | "readOnly" | "add" | "transfer" | "edit" | "noVariables" | "noTransfers" | "oneKey";
function fixture(state: State) {
  const agent: AgentParticipant & { keypad_actions: KeypadActions } = {
    type: "agent", name: "Reception", prompt: "", transfers: state === "noTransfers" ? [] : ["billing", "specialist"],
    variable_permissions: { service_request: state === "noVariables" ? ["read"] : ["read", "write"], account: ["read"] },
    keypad_actions: state === "empty" ? {} : state === "invalid" ? invalid : state === "oneKey"
      ? Object.fromEntries(keypadKeys.filter(key => key !== "8").map(key => [key, populated["6"]])) : populated,
  };
  const document: SourceDocument = {
    readOnly: state === "readOnly",
    source: { ...editorStoryFixture.source,
      participants: { ...editorStoryFixture.source.participants, intake: agent,
        billing: { type: "agent", prompt: "", name: "Billing" }, dispatch: { type: "agent", prompt: "", name: "Dispatch" },
        specialist: { type: "human", name: "Front desk", connection: { service: "web", mode: "receive", admission: "transfer" } } },
      call_variables: { sections: {
        service_request: { schema: { type: "object", properties: {
          callback_requested: { type: "boolean" }, address: { type: "object", properties: { verified: { type: ["boolean", "null"] } } },
          reference: { type: "string" }, flags: { type: "array", items: { type: "boolean" } },
        } } },
        account: { schema: { type: "object", properties: { verified: { type: "boolean" } } } },
      } },
    },
  };
  return { document, actions: agent.keypad_actions };
}

function DataTab({ state }: { state: State }) {
  const [initial] = useState(() => fixture(state));
  const [document, setDocument] = useState(initial.document);
  const [actions, setActions] = useState(initial.actions);
  const [modal, setModal] = useState<KeypadKey | "add" | null>(
    state === "edit" ? "6" : ["add", "transfer", "oneKey", "noVariables", "noTransfers"].includes(state) ? "add" : null);
  const [initialPreview, setInitialPreview] = useState(true);
  const opener = useRef<HTMLElement | null>(null);
  function open(key: KeypadKey | "add") {
    setInitialPreview(false);
    opener.current = window.document.activeElement as HTMLElement;
    setModal(key);
  }
  return <main className="min-h-screen bg-muted sm:p-6">
    <aside className="mx-auto min-h-screen w-full max-w-[34rem] border bg-background sm:min-h-[calc(100dvh-3rem)] sm:rounded-md">
      <header className="flex items-center gap-2 px-4 pt-4 text-sm font-medium"><Bot className="size-4 text-muted-foreground" />Reception</header>
      <Tabs value="data" className="gap-0">
        <div className="border-b px-4 py-3"><TabsList aria-label="Agent settings"><TabsTrigger value="data">Data</TabsTrigger></TabsList></div>
        <TabsContent value="data" className="m-0 space-y-6 p-4">
          <SectionPermissionMatrix agentKey="intake" document={document} onChange={setDocument} />
          <KeypadSection participantKey="intake" document={document} actions={actions} onAdd={() => open("add")} onEdit={open}
            onDelete={key => setActions(current => { const next = { ...current }; delete next[key]; return next; })} />
        </TabsContent>
      </Tabs>
      {modal && <KeypadActionModal document={document} participantKey="intake" actions={actions} editingKey={modal === "add" ? undefined : modal}
        initialType={initialPreview && (state === "transfer" || state === "noTransfers") ? "transfer" : "variable"}
        onClose={() => setModal(null)} returnFocus={() => opener.current?.focus()} onSave={(key, action) => {
          const next = { ...actions };
          if (modal !== "add") delete next[modal];
          setActions({ ...next, [key]: action });
          setModal(null);
        }} />}
    </aside>
  </main>;
}

function KeypadStory({ state, theme }: { state: State; theme: "light" | "dark" }) {
  return <EditorTheme theme={theme}><DataTab key={state} state={state} /></EditorTheme>;
}

const meta = {
  title: "Vxpipe/Console/Flow editor/components/Keypad actions",
  component: KeypadStory,
  parameters: { layout: "fullscreen" },
  args: { theme: "light", state: "populated" },
  argTypes: { theme: { control: "select", options: ["light", "dark"] }, state: { control: false } },
} satisfies Meta<typeof KeypadStory>;
export default meta;
type Story = StoryObj<typeof meta>;
export const DataTabEmpty: Story = { args: { state: "empty" } };
export const DataTabPopulated: Story = {};
export const InvalidTargets: Story = { args: { state: "invalid" } };
export const ReadOnly: Story = { args: { state: "readOnly" } };
export const AddVariable: Story = { args: { state: "add" }, play: async ({ canvasElement }) => {
  const page = within(canvasElement.ownerDocument.body);
  const modal = within(await page.findByRole("dialog"));
  const trigger = modal.getByRole("combobox", { name: "Variable" });
  await expect(trigger).toHaveAttribute("aria-expanded", "false");
  await userEvent.click(trigger);
  const search = await page.findByPlaceholderText("Search variables");
  await userEvent.type(search, "verified");
  await expect(page.getAllByRole("option")).toHaveLength(1);
  await expect(page.getByRole("option")).toHaveTextContent("service_request.address.verified");
} };
export const AddTransfer: Story = { args: { state: "transfer" } };
export const EditExisting: Story = { args: { state: "edit" } };
export const NoWritableVariables: Story = { args: { state: "noVariables" } };
export const NoTransferDestinations: Story = { args: { state: "noTransfers" } };
export const OneKeyAvailable: Story = { args: { state: "oneKey" } };

