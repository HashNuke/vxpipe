import type { InspectorProps, NamedService, PhoneNumberLoader } from "../flowEditor/inspectorTypes";
import { useState } from "react";
import { Check, ChevronsUpDown, Headphones, Phone, Server } from "lucide-react";
import { Button } from "../components/ui/button";
import { Command, CommandEmpty, CommandInput, CommandItem, CommandList } from "../components/ui/command";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";
import { PhoneConnectionDialog } from "../flowEditor/phone-connection-dialog";
import { editSource } from "../flowEditor/editSource";
import { FlowEditor } from "../flowEditor/flow-editor";
import { pageSnapshot } from "../flowEditor/page-fixtures";
import {
  storyPhoneNumbers,
  storyTelnyx,
  storyTwilio,
  storyTwilioNumbers,
} from "../flowEditor/phone-number-fixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { VoiceCatalogContext } from "../voiceCatalog";
import { storyVoiceCatalog } from "../voiceCatalogFixtures";
import { ConnectionFields } from "../flowEditor/connection-fields";
import { incomingNumberFor } from "../flowEditor/incoming-number";
import type { CallerId } from "../flowEditor/types";
import { Input } from "../components/ui/input";
import { effectiveParticipantName } from "../flowEditor/participant-names";
import type { Account } from "./SipReview";

// Only the preview needs a placeholder for the current phone-only validator.
// The SIP picker identifies each account by service, never by this number.
const fixtureNumber = "+12025550123";

const loadNumbers: PhoneNumberLoader = (service, ...args) =>
  (service === storyTwilio.key ? storyTwilioNumbers : storyPhoneNumbers)(service, ...args);

function connections(
  accounts: Account[],
  services: NamedService[],
  selected: string,
  detail: string,
  incoming: boolean,
) {
  return [
    { id: "web", icon: Headphones, provider: "WebRTC", detail: "Browser audio", service: "web" },
    ...[storyTelnyx, storyTwilio].map((provider) => {
      const connected = services.some((service) => service.key === provider.key);
      return {
        id: provider.key,
        icon: Phone,
        provider: provider.name,
        service: provider.key,
        disabled: !connected,
        detail: !connected
          ? "Not connected"
          : selected === provider.key
            ? detail
            : incoming
              ? "Choose a phone number"
              : "Choose caller ID",
      };
    }),
    ...accounts.map((account, index) => ({
      id: "sip-" + index,
      icon: Server,
      provider: "Asterisk",
      service: "asterisk-" + index,
      number: fixtureNumber,
      detail: account.name + (account.extension ? " · Ext. " + account.extension : " · " + account.username),
    })),
  ];
}

function ConnectionPicker({
  accounts,
  services,
  document,
  participantKey,
  onChange,
  issues,
  extension,
  onExtensionChange,
}: InspectorProps & {
  extension: string;
  onExtensionChange: (value: string) => void;
  services: NamedService[];
  accounts: Account[];
  participantKey: string;
}) {
  const [open, setOpen] = useState(false);
  const [phone, setPhone] = useState<NamedService>();
  const caller = document.source.participants[participantKey];
  if (caller?.type !== "human") return null;
  const connection = caller.connection;
  const login = storyTelnyx.sip_credentials.find(
    (item) => item.service === connection.service && item.id === connection.sip_credential_id,
  );
  const selected = login ? storyTelnyx.key : connection.service;
  const incoming = document.source.incoming_call?.caller === participantKey;
  const label = incoming ? "Incoming connection" : "Transfer connection";
  const callerId = connection.caller_id;
  const from =
    callerId?.type === "incoming_number"
      ? incomingNumberFor(connection.service, document.source)
      : callerId?.number;
  const summary = incoming
    ? connection.number
    : from
      ? "Caller ID · " + from + (callerId?.type === "incoming_number" ? " (incoming)" : "")
      : "Choose caller ID";
  const options = connections(
    accounts,
    services,
    selected,
    [login?.username, summary].filter(Boolean).join(" · "),
    incoming,
  );
  const current = options.find((item) => item.service === selected);
  const editing = phone?.key === selected;
  function assign(service: string, number?: string, loginId?: string, choice?: CallerId) {
    onChange(
      editSource(document, (source) => {
        const human = source.participants[participantKey];
        if (human?.type !== "human") return;
        const web = service === "web";
        const sipAccount = service.startsWith("asterisk-");
        const keepDestination = !connection.service.startsWith("asterisk-") && connection.service !== "web";
        const destination =
          keepDestination && connection.number_from_variable
            ? { number_from_variable: connection.number_from_variable }
            : { number: keepDestination ? connection.number : "" };
        human.connection = {
          service,
          mode: incoming || web ? "receive" : "dial",
          admission: incoming ? "start_call" : "transfer",
          ...(web
            ? {}
            : incoming
              ? { number }
              : sipAccount
                ? { number: fixtureNumber, caller_id: { type: "number" as const, number: fixtureNumber } }
                : { ...destination, caller_id: choice }),
          ...(loginId ? { sip_credential_id: loginId } : {}),
        };
      }),
    );
    setPhone(undefined);
  }
  function preview(option: (typeof options)[number]) {
    const Icon = option.icon;
    return (
      <span className="flex min-w-0 items-center gap-3 text-left">
        <Icon aria-hidden className="size-5 shrink-0 text-muted-foreground" />
        <span className="min-w-0">
          <span className="block font-medium">{option.provider}</span>
          <span className="block truncate text-xs text-muted-foreground">{option.detail}</span>
        </span>
      </span>
    );
  }

  const agents = Object.entries(document.source.participants).filter(([, value]) => value.type === "agent");
  const senders = agents
    .filter(([, value]) => value.type === "agent" && value.transfers?.includes(participantKey))
    .map(([key]) => effectiveParticipantName(document.source, key));
  const help =
    agents.length === 1
      ? effectiveParticipantName(document.source, agents[0]![0]) + " → Transfers"
      : "an agent’s Transfers tab";
  const picker = (
    <div className="space-y-2">
      {!incoming && (
        <p className="mb-4 text-sm text-muted-foreground">
          {senders.length
            ? "Transfers from " + senders.join(", ")
            : "No agent transfers here yet. Add this participant as a destination in " + help + "."}
        </p>
      )}
      <p className="font-medium">{label}</p>
      <Popover open={open} onOpenChange={setOpen}>
        <PopoverTrigger asChild>
          <Button
            type="button"
            variant="outline"
            role="combobox"
            aria-label={label}
            aria-expanded={open}
            disabled={document.readOnly}
            className="h-auto w-full justify-between py-2 font-normal"
            onKeyDown={(event) => {
              if (event.key === "ArrowDown" || event.key === "Enter") {
                event.preventDefault();
                setOpen(true);
              }
            }}
          >
            {current ? preview(current) : "Choose a connection"}
            <ChevronsUpDown className="size-4 shrink-0 text-muted-foreground" />
          </Button>
        </PopoverTrigger>
        <PopoverContent
          align="start"
          className="w-[var(--radix-popover-trigger-width)] p-0"
          onCloseAutoFocus={(event) => {
            if (phone) event.preventDefault();
          }}
        >
          <Command label="Connections" defaultValue={current?.id} loop>
            <CommandInput aria-label="Search connections" placeholder="Search connections…" />
            <CommandList className="max-h-[min(18rem,calc(var(--radix-popover-content-available-height)-3rem))] p-1">
              <CommandEmpty>No matching connections.</CommandEmpty>
              {options.map((option) => (
                <CommandItem
                  key={option.id}
                  disabled={"disabled" in option && option.disabled}
                  value={option.id}
                  keywords={[option.provider, option.detail]}
                  className="justify-between py-2.5"
                  onSelect={() => {
                    setOpen(false);
                    const service = services.find((item) => item.key === option.service);
                    if (service) setPhone(service);
                    else assign(option.service, "number" in option ? option.number : undefined);
                  }}
                >
                  {preview(option)}
                  {option === current && <Check aria-hidden className="size-4" />}
                </CommandItem>
              ))}
            </CommandList>
          </Command>
        </PopoverContent>
      </Popover>
      {phone && (
        <PhoneConnectionDialog
          incoming={incoming}
          staffCallerId={
            incoming
              ? undefined
              : {
                  current: editing ? callerId : undefined,
                  incomingNumber: (service) => incomingNumberFor(service, document.source),
                }
          }
          fixedService
          services={[phone]}
          loadNumbers={loadNumbers}
          currentService={editing ? connection.service : phone.key}
          currentLogin={editing ? login?.id : undefined}
          currentNumber={incoming && editing ? connection.number : undefined}
          onCancel={() => setPhone(undefined)}
          onSelect={(service, number, choice, loginId) => assign(service, number, loginId, choice)}
        />
      )}
    </div>
  );
  if (incoming) return picker;
  if (selected.startsWith("asterisk-"))
    return (
      <div className="space-y-4">
        {picker}
        <label className="block text-sm font-medium">
          Destination extension
          <Input
            className="mt-2"
            placeholder="e.g. 1001"
            inputMode="numeric"
            value={extension}
            onChange={(event) => onExtensionChange(event.target.value)}
            disabled={document.readOnly}
          />
        </label>
        <p className="text-xs text-muted-foreground">The PBX sets the caller ID for this SIP account.</p>
      </div>
    );
  return (
    <ConnectionFields
      transferPicker={picker}
      document={document}
      participantKey={participantKey}
      services={services}
      onChange={onChange}
      loadNumbers={loadNumbers}
      issues={issues}
    />
  );
}

export function SipFlow({
  accounts,
  back,
  twilioConnected,
  telnyxEntry,
  connectedTransfer,
}: {
  accounts: Account[];
  back: () => void;
  twilioConnected: boolean;
  telnyxEntry: boolean;
  connectedTransfer: boolean;
}) {
  // Extension dialing is preview-only until SIP accounts have a runtime contract.
  const [extensions, setExtensions] = useState<Record<string, string>>({});
  const services = twilioConnected ? [storyTelnyx, storyTwilio] : [storyTelnyx];
  const snapshot = pageSnapshot("default");
  snapshot.saved = { flowId: "library", revision: 3, publishedRevision: null };
  snapshot.document.source.name = "Library enquiries";
  snapshot.document.source.participants = {
    caller: {
      type: "human",
      name: "Member",
      connection: {
        service: telnyxEntry ? "telnyx" : "asterisk-0",
        number: telnyxEntry ? "+15550001000" : fixtureNumber,
        mode: "receive",
        admission: "start_call",
      },
    },
    intake: {
      type: "agent",
      name: "Librarian",
      prompt:
        "Help the member with their library account. Answer questions about opening hours and explain how to renew borrowed books.",
    },
  };
  if (connectedTransfer) {
    snapshot.document.source.participants.desk = {
      type: "human",
      name: "Front desk",
      connection: {
        service: "telnyx",
        mode: "dial",
        admission: "transfer",
        number: "+12025550183",
        caller_id: { type: "incoming_number" },
      },
    };
    const agent = snapshot.document.source.participants.intake;
    if (agent?.type === "agent") agent.transfers = ["desk"];
  }
  delete snapshot.document.source.call_variables;
  return (
    <VoiceCatalogContext.Provider value={storyVoiceCatalog}>
      <FlowEditor
        snapshot={snapshot}
        catalog={modelCatalogFixture}
        lookups={{
          renderConnection: (props) => (
            <ConnectionPicker
              {...props}
              accounts={accounts}
              services={services}
              extension={extensions[props.participantKey] ?? ""}
              onExtensionChange={(value) =>
                setExtensions((previous) => ({ ...previous, [props.participantKey]: value }))
              }
            />
          ),
          phoneNumbers: loadNumbers,
          telephonyServices: services,
          credentialNames: {},
          mcpIntegrations: [],
        }}
        backHref="#integrations"
        servicesHref="#integrations"
        onNavigate={back}
        onReload={async () => snapshot}
        execute={async (request) =>
          request.action === "publish"
            ? { status: 200, revision: request.revision }
            : { status: 201, revision: (request.revision ?? 0) + 1, flowId: request.flowId }
        }
      />
    </VoiceCatalogContext.Provider>
  );
}
