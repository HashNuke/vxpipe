import { storyTelnyx } from "./phone-number-fixtures";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, userEvent, within } from "storybook/test";
import page from "./flow_editor.stories";
import { editorStoryFixture } from "./editorFixtures";
import { keypadKeys, type KeypadActions } from "./keypad-actions";
import type { AgentParticipant, SourceDocument } from "./types";

const populated: KeypadActions = {
  caller: {
    "6": { type: "transfer", participant: "billing" },
    "1": { type: "variable", section: "service_request", path: ["callback_requested"] },
    "*": { type: "variable", section: "service_request", path: ["address", "verified"] },
    "#": { type: "transfer", participant: "specialist" },
  },
};
const invalid: KeypadActions = {
  caller: {
    "1": { type: "variable", section: "account", path: ["verified"] },
    "2": { type: "variable", section: "service_request", path: ["deleted"] },
    "3": { type: "variable", section: "service_request", path: ["reference"] },
    "6": { type: "transfer", participant: "dispatch" },
    "7": { type: "transfer", participant: "removed" },
  },
};

type State = "empty" | "populated" | "invalid" | "readOnly" | "add" | "transfer" | "edit" | "noVariables" | "noTransfers" | "oneKey" | "human" | "humanEmpty" | "humanAdd" | "humanNoTargets";
function fixture(state: State) {
  const human = state.startsWith("human");
  const agent: AgentParticipant = {
    type: "agent", name: "Reception", prompt: "Ask the caller which department they need. Confirm the request before transferring them to the front desk or billing agent.", transfers: state === "noTransfers" ? [] : ["billing", "specialist"],
    variable_permissions: { service_request: state === "noVariables" ? ["read"] : ["read", "write"], account: ["read"] },
  };
  if (!human && state !== "empty") {
    agent.keypad_actions = state === "invalid" ? invalid : state === "oneKey"
      ? { caller: Object.fromEntries(keypadKeys.filter(key => key !== "8").map(key => [key, { type: "transfer", participant: "billing" }])) }
      : populated;
  }
  const document: SourceDocument = {
    readOnly: state === "readOnly",
    flowDefinition: { ...editorStoryFixture.flowDefinition,
      participants: { ...editorStoryFixture.flowDefinition.participants, intake: agent,
        billing: { type: "agent", prompt: "Help the caller with billing questions. Ask for the invoice reference and confirm the amount before discussing payment options.", name: "Billing" }, dispatch: { type: "agent", prompt: "Help the caller with dispatch requests. Confirm the delivery address and preferred time before arranging a pickup.", name: "Dispatch" },
        specialist: { type: "human", name: "Front desk", connection: { service: storyTelnyx.key, mode: "dial", admission: "transfer", number: "+15550001000" } } },
      call_variables: { sections: {
        service_request: { schema: { type: "object", properties: {
          callback_requested: { type: "boolean" }, address: { type: "object", properties: { verified: { type: ["boolean", "null"] } } },
          reference: { type: "string" }, flags: { type: "array", items: { type: "boolean" } },
        } } },
        account: { schema: { type: "object", properties: { verified: { type: "boolean" } } } },
      } },
    },
  };
  if (state === "human" || state === "humanAdd") {
    document.flowDefinition.participants.specialist!.keypad_actions = {
      self: {
        "9": { type: "transfer", participant: "intake" },
      },
      caller: {
        "9": { type: "transfer", participant: "billing" },
        "1": { type: "transfer", participant: "dispatch" },
      },
    };
  }
  if (state === "humanNoTargets") {
    for (const [key, participant] of Object.entries(document.flowDefinition.participants)) {
      if (participant.type === "agent") delete document.flowDefinition.participants[key];
    }
    document.flowDefinition.incoming_call = { ...document.flowDefinition.incoming_call!, handled_by: "specialist" };
  }
  return document;
}

const meta = {
  title: "Vxpipe/Console/Flow Editor/components/Keypad actions",
  component: page.component,
  decorators: page.decorators,
  parameters: page.parameters,
  args: { ...page.args },
  argTypes: { theme: { control: "select", options: ["dark", "light"] }, initialDocument: { control: false } },
} satisfies Meta<typeof page.component>;
export default meta;
type Story = StoryObj<typeof meta>;

function preview(state: State): Story {
  return { args: { initialDocument: fixture(state) }, play: async ({ canvasElement }) => {
    const body = within(canvasElement.ownerDocument.body);
    await userEvent.click(await body.findByText(state.startsWith("human") ? "Front desk" : "Reception", { exact: true, selector: ".react-flow__node *" }));
    await userEvent.click(await body.findByRole("tab", { name: "Data" }));
    const keypad = within(await body.findByRole("region", { name: "Keypad" }));
    if (state === "edit") await userEvent.click(keypad.getByRole("button", { name: "Edit Caller key 6" }));
    else if (["add", "transfer", "oneKey", "noVariables", "noTransfers", "humanAdd", "humanNoTargets"].includes(state)) {
      await userEvent.click(keypad.getByRole("button", { name: "Add" }));
      if (state === "transfer" || state === "noTransfers") await userEvent.click(await body.findByRole("radio", { name: "Transfer" }));
      if (state === "add") {
        await userEvent.click(await body.findByRole("combobox", { name: "Variable" }));
        await userEvent.type(await body.findByPlaceholderText("Search variables"), "verified");
        await expect(body.getByRole("option")).toHaveTextContent("service_request.address.verified");
      }
    }
  } };
}

export const DataTabEmpty = preview("empty");
export const DataTabPopulated = preview("populated");
export const InvalidTargets = preview("invalid");
export const ReadOnly = preview("readOnly");
export const AddVariable = preview("add");
export const AddTransfer = preview("transfer");
export const EditExisting = preview("edit");
export const NoWritableVariables = preview("noVariables");
export const NoTransferDestinations = preview("noTransfers");
export const OneKeyAvailable = preview("oneKey");
export const HumanDataTab = preview("human");
export const HumanDataTabEmpty = preview("humanEmpty");
export const HumanAddTransfer = preview("humanAdd");
export const HumanNoDestinations = preview("humanNoTargets");
