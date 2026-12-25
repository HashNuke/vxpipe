import type { AsteriskAccount, EditorLookups, InspectorProps, NamedService, PhoneNumberLoader } from "./inspectorTypes";
import { useState, type ReactNode } from "react";
import { Check, ChevronsUpDown, Headphones, Phone, Server } from "lucide-react";
import { Button } from "../components/ui/button";
import { Command, CommandEmpty, CommandInput, CommandItem, CommandList } from "../components/ui/command";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";
import { PhoneConnectionDialog } from "./phone-connection-dialog";
import { editSource } from "./editSource";
import { ConnectionFields } from "./connection-fields";
import { incomingNumberFor } from "./incoming-number";
import { connectionRole, selectedConnection, type ConnectionRole, type ConnectionSelection } from "./connection-selection";
import { TextField } from "./editor-fields";
import { useIssueField } from "./issue-context";
import { isAsteriskService } from "../sipCredentials";
import { effectiveParticipantName } from "./participant-names";

export function ParticipantConnection({ lookups, ...props }: InspectorProps & {
  participantKey: string;
  lookups: Pick<EditorLookups, "telephonyServices" | "phoneNumbers" | "renderConnection" | "asteriskAccounts">;
}) {
  return lookups.renderConnection?.(props) ?? (
    <ConnectionPicker
      {...props}
      services={lookups.telephonyServices}
      accounts={lookups.asteriskAccounts}
      loadNumbers={lookups.phoneNumbers}
    />
  );
}

function connections(
  accounts: AsteriskAccount[],
  services: NamedService[],
  selected: string,
  detail: string,
  role: ConnectionRole,
) {
  const web = { id: "web", icon: Headphones, provider: "WebRTC", detail: "Browser audio", service: "web" } as const;
  return [
    ...(role === "outgoing" ? [] : [web]),
    ...(["telnyx", "twilio"] as const).flatMap((kind) => {
      const connected = services.filter((service) => service.provider === kind);
      const name = kind === "telnyx" ? "Telnyx" : "Twilio";
      const action = {
        incoming: "Choose a phone number",
        outgoing: kind === "telnyx" ? "Choose connection type" : "Voice calls",
        transfer: "Choose caller ID",
      }[role];
      const items = connected.length ? connected : [{ key: kind, name }];
      return items.map((provider) => {
        return {
          id: "phone-" + provider.key,
          icon: Phone,
          provider: connected.length > 1 ? name + " · " + provider.name : name,
          service: provider.key,
          disabled: !connected.length,
          detail: !connected.length
            ? "Not connected"
            : selected === provider.key && detail
              ? detail
              : action,
        };
      });
    }),
    ...(role === "outgoing" ? [] : accounts).map((account, index) => ({
      id: "sip-" + index,
      icon: Server,
      provider: "Asterisk",
      service: account.service,
      account,
      detail: account.name + (account.extension ? " · Ext. " + account.extension : ""),
    })),
  ];
}

export function ConnectionPicker({
  accounts = [],
  services,
  document,
  participantKey,
  onChange,
  issues,
  loadNumbers,
}: InspectorProps & {
  loadNumbers?: PhoneNumberLoader;
  services: NamedService[];
  accounts?: AsteriskAccount[];
  participantKey: string;
}) {
  const [open, setOpen] = useState(false);
  const [phone, setPhone] = useState<NamedService>();
  const path = ["participants", participantKey, "connection"];

  const caller = document.flowDefinition.participants[participantKey];
  if (caller?.type !== "human") return null;
  const connection = caller.connection;
  const parent = services.find((s) =>
    s.sip_credentials?.some(
      (login) => login.service === connection.service && login.id === connection.sip_credential_id,
    ),
  );
  const login = parent?.sip_credentials?.find(
    (item) => item.service === connection.service && item.id === connection.sip_credential_id,
  );
  const selected = parent?.key ?? connection.service;
  const role = connectionRole(document.flowDefinition, participantKey);
  const incoming = role === "incoming";
  const outgoing = role === "outgoing";
  const label = {
    incoming: "Incoming connection",
    outgoing: "Outgoing connection",
    transfer: "Transfer connection",
  }[role];
  const missingLogin = !isAsteriskService(selected) && !login &&
    (connection.sip_credential_id !== undefined || connection.connection_type === "sip");
  const callerId = connection.caller_id;
  const from =
    callerId?.type === "incoming_number"
      ? incomingNumberFor(connection.service, document.flowDefinition)
      : callerId?.number;
  const callerIdLabel = from
    ? "Caller ID · " + from + (callerId?.type === "incoming_number" ? " (incoming)" : "")
    : "Choose caller ID";
  const transport = services.find(service => service.key === selected)?.provider === "telnyx" ? "WebSocket" : "Voice calls";
  const detail = outgoing
    ? (login ? "SIP · " + login.username : transport)
    : [login?.username, incoming ? connection.number : callerIdLabel].filter(Boolean).join(" · ");
  const options = connections(accounts, services, selected, detail, role);
  const current = missingLogin ? undefined : options.find((item) => item.service === selected);
  const editing = phone?.key === selected;
  function assign(selection: ConnectionSelection) {
    onChange(editSource(document, (flowDefinition) => {
      const human = flowDefinition.participants[participantKey];
      if (human?.type === "human") {
        human.connection = selectedConnection(role, human.connection, selection);
      }
    }));
    setPhone(undefined);
  }
  const agents = Object.entries(document.flowDefinition.participants).filter(([, value]) => value.type === "agent");
  const senders = agents
    .filter(([, value]) => value.type === "agent" && value.transfers?.includes(participantKey))
    .map(([key]) => effectiveParticipantName(document.flowDefinition, key));
  const help =
    agents.length === 1
      ? effectiveParticipantName(document.flowDefinition, agents[0]![0]) + " → Transfers"
      : "an agent’s Transfers tab";
  function changeExtension(value: string) {
    onChange(
      editSource(document, (flowDefinition) => {
        const human = flowDefinition.participants[participantKey];
        if (human?.type === "human") human.connection.number = value;
      }),
    );
  }
  const picker = (
    <ConnectionPickerView
      label={label}
      readOnly={document.readOnly}
      unavailable={isAsteriskService(selected) || missingLogin}
      transferHint={role !== "transfer" ? undefined : senders.length
        ? "Transfers from " + senders.join(", ")
        : "No agent transfers here yet. Add this agent as a destination in " + help + "."}
      open={open} setOpen={setOpen}
      currentId={current?.id}
      options={options.map(option => ({
        id: option.id,
        icon: option.icon,
        provider: option.provider,
        detail: option.detail,
        disabled: "disabled" in option && option.disabled,
        select: () => {
          const service = services.find(item => item.key === option.service);
          if (service && (!outgoing || service.provider === "telnyx")) {
            setPhone(service);
          } else {
            assign({ service: option.service, loginId: "account" in option ? option.account.id : undefined });
          }
        },
      }))}
      dialog={phone && !document.readOnly && (
        <PhoneConnectionDialog
          incoming={incoming}
          staffCallerId={role === "transfer" ? {
            current: editing ? callerId : undefined,
            incomingNumber: (service) => incomingNumberFor(service, document.flowDefinition),
          } : undefined}
          fixedService
          services={[phone]}
          loadNumbers={loadNumbers}
          currentService={editing ? connection.service : phone.key}
          currentLogin={missingLogin && phone.provider === "telnyx" ? "" : editing ? login?.id : undefined}
          currentNumber={incoming && editing ? connection.number : undefined}
          onCancel={() => setPhone(undefined)}
          onSelect={(service, number, callerId, loginId) => assign({ service, number, callerId, loginId })}
        />
      )}
    />
  );
  return (
    <ConnectionGroup path={path} issues={issues} picker={picker}>
      {!incoming && (
        role === "transfer" && isAsteriskService(selected) ? (
          <TextField
            label="Destination extension"
            path={[...path, "number"]}
            issues={issues}
            placeholder="e.g. 1001"
            hint="The PBX sets the caller ID for this SIP account."
            value={connection.number ?? ""}
            onChange={changeExtension}
            disabled={document.readOnly}
          />
        ) : role === "transfer" && selected === "web" ? (
          <p className="text-xs text-muted-foreground">This person joins over the web when a transfer invites them.</p>
        ) : (
          <ConnectionFields document={document} participantKey={participantKey} onChange={onChange} issues={issues} />
        )
      )}
    </ConnectionGroup>
  );
}

function ConnectionGroup({
  path,
  issues,
  picker,
  children,
}: {
  path: string[];
  issues: InspectorProps["issues"];
  picker: ReactNode;
  children: ReactNode;
}) {
  const { ref, errors } = useIssueField(path, issues, false);
  const callerIdPath = [...path, "caller_id"];
  const { ref: callerIdRef, errors: callerIdErrors } = useIssueField(callerIdPath, issues, false);
  return (
    <div
      ref={ref}
      tabIndex={-1}
      data-field-path={JSON.stringify(path)}
      className="space-y-4 outline-none focus-visible:ring-2 focus-visible:ring-ring"
    >
      <div ref={callerIdRef} tabIndex={-1} data-field-path={JSON.stringify(callerIdPath)}
        className="outline-none focus-visible:ring-2 focus-visible:ring-ring">
        {picker}
      </div>
      {[...errors, ...callerIdErrors].map((issue, index) => (
        <p key={index} className="text-xs text-destructive">
          {issue.reason}
        </p>
      ))}
      {children}
    </div>
  );
}

export function ConnectionPickerView({ open, setOpen, label, readOnly, unavailable, transferHint, currentId, options, dialog }: {
  open: boolean;
  setOpen: (open: boolean) => void;
  label: string;
  readOnly: boolean;
  unavailable: boolean;
  transferHint?: string;
  currentId?: string;
  options: {
    id: string;
    icon: typeof Headphones;
    provider: string;
    detail: string;
    disabled?: boolean;
    select: () => void;
  }[];
  dialog?: ReactNode;
}) {
  const [search, setSearch] = useState("");
  const current = options.find(option => option.id === currentId);
  function changeOpen(next: boolean) {
    if (!next) setSearch("");
    setOpen(next);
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

  return (
    <div className="space-y-2">
      {transferHint && <p className="mb-4 text-sm text-muted-foreground">{transferHint}</p>}
      <p className="font-medium">{label}</p>
      <Popover open={open} onOpenChange={changeOpen}>
        <PopoverTrigger asChild>
          <Button
            type="button"
            variant="outline"
            role="combobox"
            aria-label={label}
            aria-expanded={open}
            disabled={readOnly}
            className="h-auto w-full justify-between py-2 font-normal"
            onKeyDown={(event) => {
              if (event.key === "ArrowDown" || event.key === "Enter") {
                event.preventDefault();
                setOpen(true);
              }
            }}
          >
            {current
              ? preview(current)
              : unavailable
                ? "SIP account unavailable · Choose another"
                : "Choose a connection"}
            <ChevronsUpDown className="size-4 shrink-0 text-muted-foreground" />
          </Button>
        </PopoverTrigger>
        <PopoverContent
          align="start"
          className="w-[var(--radix-popover-trigger-width)] p-0"
          onCloseAutoFocus={(event) => {
            if (dialog) event.preventDefault();
          }}
        >
          <Command label="Connections" defaultValue={current?.id} loop>
            <CommandInput aria-label="Search connections" placeholder="Search connections…"
              value={search} onValueChange={setSearch} />
            <CommandList className="max-h-[min(18rem,calc(var(--radix-popover-content-available-height)-3rem))] p-1">
              <CommandEmpty>No matching connections.</CommandEmpty>
              {options.map((option) => (
                <CommandItem
                  key={option.id}
                  disabled={option.disabled}
                  value={option.id}
                  keywords={[option.provider, option.detail]}
                  className="justify-between py-2.5"
                  onSelect={() => {
                    changeOpen(false);
                    option.select();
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
      {dialog}
    </div>
  );
}
