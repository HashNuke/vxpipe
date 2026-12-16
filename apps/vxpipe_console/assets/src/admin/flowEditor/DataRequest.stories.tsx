import { createContext, useContext, useState, type ReactNode } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, userEvent, within } from "storybook/test";
import page from "./flow_editor.stories";
import "../admin.css";

import { Check, ChevronsUpDown } from "lucide-react";
import { Button } from "../components/ui/button";
import { Input } from "../components/ui/input";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
import { Command, CommandEmpty, CommandInput, CommandItem, CommandList } from "../components/ui/command";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";
import { editorStoryFixture } from "./editorFixtures";
import { agent } from "./edits";
import { setTool } from "./tool-edits";
import { booleanPaths } from "./keypad-actions";
import { PlatformToolEditor, type PlatformToolEditorProps } from "./platform-tool-editor";
import type { ToolSelection } from "./types";

const destinations = ["https://example.com/crm", "https://example.com/verify"];
const defaults = { url: "", field: "", timeout: "120", retries: "1" };
type Settings = typeof defaults;
const example = { ...defaults, url: destinations[0]!, field: "crm_info.acquired" };
const selectStyle = "mt-1.5 h-9 w-full rounded-md border border-control-border bg-background px-2 font-normal";
const hint = "text-xs leading-5 text-muted-foreground";

function SettingsForm({ saved, onSave, onClose, available, fields }: {
  saved?: Settings; onSave: (value: Settings) => void; onClose: () => void; available: boolean; fields: string[];
}) {
  const [draft, setDraft] = useState(saved ?? defaults);
  const [open, setOpen] = useState(false);
  const valid = available && destinations.includes(draft.url) && fields.includes(draft.field) && Number.isSafeInteger(Number(draft.timeout))
    && Number(draft.timeout) > 0 && draft.retries !== "" && Number.isSafeInteger(Number(draft.retries)) && Number(draft.retries) >= 0;
  return <form className="space-y-4 text-sm" onSubmit={event => { event.preventDefault(); if (valid) onSave(draft); }}>
    <DialogHeader className="text-left">
      <DialogTitle>{saved ? "Edit tool" : "Add tool"}</DialogTitle>
      <DialogDescription>platform · data_request</DialogDescription>
    </DialogHeader>
    <div className="space-y-1">
      <label className="block font-medium">Webhook URL (required)
        <select required disabled={!available} className={selectStyle} value={draft.url}
          onChange={event => setDraft({ ...draft, url: event.target.value, field: "" })}>
          <option value="">Choose an approved URL</option>
          {available && destinations.map(url => <option key={url}>{url}</option>)}
        </select>
      </label>
      {!available && <p role="alert" className="text-destructive">Ask an admin to add an approved HTTPS URL.</p>}
    </div>
    <div className="space-y-1">
      <label className="block font-medium" id="success-label">Success field (required)</label>
      <p id="success-scope" className={hint}>Search only includes boolean fields in variable sections this agent can access.</p>
      <Popover open={open} onOpenChange={setOpen}>
        <PopoverTrigger asChild>
          <Button type="button" variant="outline" role="combobox" aria-expanded={open} aria-labelledby="success-label"
            aria-describedby="success-scope" aria-required="true" className="w-full justify-between font-normal">
            <span className="truncate">{draft.field || "Choose a boolean variable"}</span><ChevronsUpDown className="size-4" />
          </Button>
        </PopoverTrigger>
        <PopoverContent align="start" className="w-[var(--radix-popover-trigger-width)] p-0">
          <Command>
            <CommandInput aria-label="Search boolean variables" placeholder="Search boolean variables…" />
            <CommandList className="max-h-48">
              <CommandEmpty>{fields.length ? "No matching boolean variables." : "No boolean variables available. Check section access in Data."}</CommandEmpty>
              {fields.map(field => <CommandItem key={field} value={field} onSelect={() => { setDraft({ ...draft, field }); setOpen(false); }}>
                <Check className={draft.field === field ? "size-4" : "invisible size-4"} />{field}
              </CommandItem>)}
            </CommandList>
          </Command>
        </PopoverContent>
      </Popover>
    </div>
    <div className="space-y-2">
      <div className="grid grid-cols-2 gap-3">
        <label className="font-medium">Timeout (seconds)
          <Input className="mt-1.5 font-normal" required type="number" min={1} value={draft.timeout} onChange={event => setDraft({ ...draft, timeout: event.target.value })} />
        </label>
        <label className="font-medium">Retry limit
          <Input className="mt-1.5 font-normal" required type="number" min={0} value={draft.retries} onChange={event => setDraft({ ...draft, retries: event.target.value })} />
        </label>
      </div>
      <p className={hint}>The agent can retry after the timeout. Set 0 to disable retries.</p>
    </div>
    <DialogFooter className="flex-row justify-end">
      <Button type="button" variant="outline" onClick={onClose}>Cancel</Button>
      <Button type="submit" disabled={!valid}>Save tool</Button>
    </DialogFooter>
  </form>;
}

const binding: ToolSelection = { type: "platform", tool: "data_request", conversation_mode: "non_blocking" };

// Keep prototype settings out of the published flow schema.
const SettingsContext = createContext<{
  settings: Record<string, Settings>;
  save: (key: string, value: Settings) => void;
} | null>(null);

function RequestPreview({ children, available }: { children: ReactNode; available: boolean }) {
  const [settings, setSettings] = useState<Record<string, Settings>>({ intake: example });
  return <SettingsContext.Provider value={{ settings, save: (key, value) => setSettings(current => ({ ...current, [key]: value })) }}>
    <PlatformToolEditor.Provider value={{
      tool: "data_request", description: "Request live call data from an external app.",
      Editor: available ? RequestEditor : NoDestinationEditor,
      preview: key => settings[key]?.field,
    }}>{children}</PlatformToolEditor.Provider>
  </SettingsContext.Provider>;
}

function RequestEditor({ document, participantKey, onChange, onClose, available = true }: PlatformToolEditorProps & { available?: boolean }) {
  const owner = agent(document.source, participantKey);
  const preview = useContext(SettingsContext)!;
  const saved = owner.tools?.data_request ? preview.settings[participantKey] : undefined;
  const fields = Object.entries(document.source.call_variables?.sections ?? {}).flatMap(([section, { schema }]) =>
    owner.variable_permissions?.[section]?.includes("read")
      ? booleanPaths(schema, []).filter(path => path.length).map(path => [section, ...path].join("."))
      : []);
  return <Dialog open onOpenChange={visible => { if (!visible) onClose(); }}>
    <DialogContent className="max-h-[90dvh] overflow-y-auto">
      <SettingsForm saved={saved} fields={fields} available={available} onClose={onClose} onSave={settings => {
        onChange(setTool(document, participantKey, saved ? "data_request" : undefined, "data_request", binding));
        preview.save(participantKey, settings);
        onClose();
      }} />
    </DialogContent>
  </Dialog>;
}

function NoDestinationEditor(props: PlatformToolEditorProps) {
  return <RequestEditor {...props} available={false} />;
}

function fixture(configured: boolean) {
  const document = structuredClone(editorStoryFixture);
  const intake = agent(document.source, "intake");
  intake.name = "Intake";
  intake.variable_permissions = { crm_info: ["read"], appointment: ["read", "write"] };
  if (configured) intake.tools = { ...intake.tools, data_request: binding };
  document.source.call_variables = { sections: {
    crm_info: { schema: { type: "object", properties: {
      acquired: { type: ["boolean", "null"] }, matched: { type: "boolean" }, customer_name: { type: "string" },
    } } },
    appointment: { schema: { type: "object", properties: {
      date: { type: "string" }, confirmed: { type: "boolean" },
      referral: { type: "object", properties: { verified: { type: ["boolean", "null"] } } },
    } } },
    billing: { schema: { type: "object", properties: { paid: { type: "boolean" } } } },
  } };
  return document;
}

const meta = {
  title: "Vxpipe/Console/Flow editor/components/Data request",
  component: page.component,
  decorators: [...page.decorators, (Story, context) =>
    <RequestPreview available={!context.parameters.noDestinations}><Story /></RequestPreview>],
  parameters: page.parameters,
  args: { ...page.args, initialDocument: fixture(false) },
} satisfies Meta<typeof page.component>;
export default meta;
type Story = StoryObj<typeof meta>;

async function toolsPanel(canvas: HTMLElement) {
  const body = within(canvas.ownerDocument.body);
  await expect(await body.findByRole("heading", { name: "New Patient Appointment Intake" })).toBeVisible();
  await userEvent.click(await body.findByText("Intake", { selector: ".react-flow__node *" }));
  await userEvent.click(await body.findByRole("tab", { name: "Tools" }));
  return body;
}

export const Tools: Story = { play: async ({ canvasElement }) => { await toolsPanel(canvasElement); } };
export const Configure: Story = {
  play: async ({ canvasElement }) => {
    const body = await toolsPanel(canvasElement);
    await userEvent.click(await body.findByRole("button", { name: "Add tool" }));
    await userEvent.click(await body.findByRole("button", { name: "data_request" }));
    await expect(await body.findByLabelText(/Webhook URL/)).toBeRequired();
    await expect(body.getByRole("button", { name: "Save tool" })).toBeDisabled();
  },
};
export const NoDestinations: Story = { ...Configure, parameters: { noDestinations: true } };
export const Enabled: Story = {
  args: { initialDocument: fixture(true) },
  play: async ({ canvasElement }) => {
    const body = await toolsPanel(canvasElement);
    await expect(await body.findByText("crm_info.acquired")).toBeVisible();
    await expect(body.queryByText(/example.com|120s|1 retry/)).toBeNull();
  },
};
export const Edit: Story = {
  args: Enabled.args,
  play: async ({ canvasElement }) => {
    const body = await toolsPanel(canvasElement);
    await userEvent.click(await body.findByRole("button", { name: "Edit data_request" }));
    await expect(await body.findByLabelText(/Webhook URL/)).toHaveValue(example.url);
  },
};
export const Search: Story = {
  args: Enabled.args,
  play: async context => {
    await Edit.play!(context);
    const body = within(context.canvasElement.ownerDocument.body);
    await userEvent.click(body.getByRole("combobox", { name: /Success field/ }));
    await expect(await body.findByRole("option", { name: "crm_info.acquired" })).toBeVisible();
    await expect(body.getByRole("option", { name: "appointment.referral.verified" })).toBeVisible();
    await expect(body.queryByRole("option", { name: /paid|customer_name|date/ })).toBeNull();
  },
};
