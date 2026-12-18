import type { InspectorProps, NamedService, PhoneNumberLoader } from "./inspectorTypes";
import { useState, type ReactNode } from "react";
import { Check, ChevronsUpDown, Headphones, Phone, Server } from "lucide-react";
import { Button } from "../components/ui/button";
import { Command, CommandEmpty, CommandInput, CommandItem, CommandList } from "../components/ui/command";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";
import { PhoneConnectionDialog } from "./phone-connection-dialog";
import { editSource } from "./editSource";
import { ConnectionFields } from "./connection-fields";
import { incomingNumberFor } from "./incoming-number";
import type { CallerId } from "./types";
import { TextField } from "./editor-fields";
import { useIssueField } from "./issue-context";
import { isAsteriskService } from "../sipCredentials";
import { effectiveParticipantName } from "./participant-names";
import type { AsteriskAccount } from "./inspectorTypes";

function connections(
  accounts: AsteriskAccount[],
  services: NamedService[],
  selected: string,
  detail: string,
  incoming: boolean,
) {
  return [
    { id: "web", icon: Headphones, provider: "WebRTC", detail: "Browser audio", service: "web" },
    ...(["telnyx", "twilio"] as const).flatMap((kind) => {
      const connected = services.filter((service) => service.provider === kind);
      const name = kind === "telnyx" ? "Telnyx" : "Twilio";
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
            : selected === provider.key
              ? detail
              : incoming
                ? "Choose a phone number"
                : "Choose caller ID",
        };
      });
    }),
    ...accounts.map((account, index) => ({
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
  accounts,
  services,
  document,
  participantKey,
  onChange,
  issues,
  loadNumbers,
}: InspectorProps & {
  loadNumbers?: PhoneNumberLoader;
  services: NamedService[];
  accounts: AsteriskAccount[];
  participantKey: string;
}) {
  const [open, setOpen] = useState(false);
  const [phone, setPhone] = useState<NamedService>();
  const path = ["participants", participantKey, "connection"];

  const caller = document.source.participants[participantKey];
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
  const incoming = (document.source.incoming_call?.caller ?? document.source.entry_caller) === participantKey;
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
        const sipAccount = isAsteriskService(service);
        const keepDestination = !isAsteriskService(connection.service) && connection.service !== "web";
        const destination =
          keepDestination && connection.number_from_variable
            ? { number_from_variable: connection.number_from_variable }
            : { number: keepDestination ? connection.number : "" };
        human.connection = {
          service,
          mode: incoming || web ? "receive" : "dial",
          admission: incoming ? "start_call" : "transfer",
          ...(sipAccount
            ? {
                connection_type: "sip" as const,
                ...(incoming
                  ? {}
                  : { number: isAsteriskService(connection.service) ? connection.number : "" }),
              }
            : web
              ? {}
              : incoming
                ? { number }
                : { ...destination, ...(choice && { caller_id: choice }) }),
          ...(loginId ? { sip_credential_id: loginId } : {}),
        };
      }),
    );
    setPhone(undefined);
  }
  const agents = Object.entries(document.source.participants).filter(([, value]) => value.type === "agent");
  const senders = agents
    .filter(([, value]) => value.type === "agent" && value.transfers?.includes(participantKey))
    .map(([key]) => effectiveParticipantName(document.source, key));
  const help =
    agents.length === 1
      ? effectiveParticipantName(document.source, agents[0]![0]) + " → Transfers"
      : "an agent’s Transfers tab";
  function changeExtension(value: string) {
    onChange(
      editSource(document, (source) => {
        const human = source.participants[participantKey];
        if (human?.type === "human") human.connection.number = value;
      }),
    );
  }
  const picker = (
    <ConnectionPickerView
      label={label}
      readOnly={document.readOnly}
      unavailable={isAsteriskService(selected)}
      transferHint={incoming ? undefined : senders.length
        ? "Transfers from " + senders.join(", ")
        : "No agent transfers here yet. Add this participant as a destination in " + help + "."}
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
          if (service) setPhone(service);
          else assign(option.service, undefined, "account" in option ? option.account.id : undefined);
        },
      }))}
      dialog={phone && (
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
    />
  );
  if (incoming || isAsteriskService(selected))
    return (
      <ConnectionGroup path={path} issues={issues} picker={picker}>
        {!incoming && (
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
        )}
      </ConnectionGroup>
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
  return (
    <div
      ref={ref}
      tabIndex={-1}
      data-field-path={JSON.stringify(path)}
      className="space-y-4 outline-none focus-visible:ring-2 focus-visible:ring-ring"
    >
      {picker}
      {errors.map((issue, index) => (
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
  const current = options.find(option => option.id === currentId);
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
      <Popover open={open} onOpenChange={setOpen}>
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
            <CommandInput aria-label="Search connections" placeholder="Search connections…" />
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
                    setOpen(false);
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
