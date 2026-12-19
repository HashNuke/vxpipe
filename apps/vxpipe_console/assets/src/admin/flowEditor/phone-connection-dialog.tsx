import { useEffect, useEffectEvent, useId, useState } from "react";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
import { Button } from "../components/ui/button";
import { Input } from "../components/ui/input";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "../components/ui/select";
import type { NamedService, PhoneNumber, PhoneNumberLoader } from "./inspectorTypes";

import type { CallerId } from "./types";

export function PhoneConnectionDialog({ services, fixedService, currentService, currentLogin, currentNumber, incoming, callerIdMode, staffCallerId, loadNumbers, onCancel, onSelect }: {
  fixedService?: boolean; services: NamedService[]; currentService: string; currentLogin?: string; currentNumber?: string; incoming: boolean; callerIdMode?: boolean; loadNumbers?: PhoneNumberLoader;
  staffCallerId?: { current?: CallerId; incomingNumber: (service: string) => string | undefined };
  onCancel: () => void; onSelect: (service: string, number?: string, callerId?: CallerId, loginId?: string) => void;
}) {
  const eligible = services.filter((service) => service.provider === "twilio" || service.provider === "telnyx");
  const previous = eligible.find(item => item.sip_credentials?.some(login => login.service === currentService && login.id === currentLogin));
  const initial = currentLogin === undefined ? eligible.find(item => item.key === currentService) : previous ?? eligible.find(item => item.provider === "telnyx");
  const [parent, setParent] = useState(initial?.key ?? (currentLogin === undefined ? eligible[0]?.key : undefined) ?? "");
  const [loginId, setLoginId] = useState(currentLogin === undefined || previous ? currentLogin : "");
  const sip = loginId !== undefined;
  const selected = eligible.find(item => item.key === parent);
  const logins = selected?.sip_credentials ?? [];
  const login = logins.find(item => item.id === loginId);
  const service = sip ? login?.service ?? "" : parent;
  const telnyx = selected?.provider === "telnyx";
  const fixed = fixedService && eligible.length === 1;
  const incomingNumber = staffCallerId?.incomingNumber(service);
  const [search, setSearch] = useState("");
  const [query, setQuery] = useState("");
  const [page, setPage] = useState<string | null>(null);
  const [attempt, setAttempt] = useState(0);
  const [numbers, setNumbers] = useState<PhoneNumber[]>([]);
  const [nextPage, setNextPage] = useState<string | null>(null);
  const [callerMode, setCallerMode] = useState<"incoming_number" | "number" | "">(
    fixed && staffCallerId && !incomingNumber ? "number" :
      staffCallerId?.current?.type ?? (incomingNumber ? "incoming_number" : ""),
  );
  const [number, setNumber] = useState(staffCallerId?.current?.type === "number" ? staffCallerId.current.number : currentNumber ?? "");
  const callerIdPicker = callerIdMode || (staffCallerId && callerMode === "number");
  const shouldList = Boolean(incoming || callerIdPicker);
  const selectedNumber = useEffectEvent(() => number);
  const [loading, setLoading] = useState(Boolean(shouldList && service !== ""));
  const [error, setError] = useState(false);
  useEffect(() => {
    if (!shouldList || !service) return;
    const controller = new AbortController();
    setLoading(true); setError(false);
    if (page === null) setNumbers([]);
    if (!loadNumbers) { setError(true); setLoading(false); return; }
    const candidate = page === null ? selectedNumber() : "";
    const { signal } = controller;
    loadNumbers(service, query, page, signal).then(async result => {
      if (signal.aborted) return;
      const rows = result.numbers;
      let match = rows.find(item => item.number === candidate);
      // A page token belongs to the old service. Check a later-page choice
      // directly rather than walking every page of the new inventory.
      if (candidate && result.nextPage && !match) {
        const exact = await loadNumbers(service, candidate, null, signal);
        if (signal.aborted) return;
        match = exact.numbers.find(item => item.number === candidate);
      }
      if (page === null) {
        setNumbers(match ? [match, ...rows.filter(item => item.number !== candidate)] : rows);
      } else {
        setNumbers(previous => [...previous, ...rows.filter(item => !previous.some(old => old.number === item.number))]);
      }
      setNextPage(result.nextPage); setLoading(false);
    }).catch(() => { if (!signal.aborted) { setError(true); setLoading(false); } });
    return () => controller.abort();
  }, [service, query, page, attempt, shouldList, loadNumbers]);

  function changeInventory(value: string, keepSelection: boolean) {
    if (staffCallerId && !(keepSelection && callerMode === "number")) {
      setCallerMode(staffCallerId.incomingNumber(value) ? "incoming_number" : fixed ? "number" : "");
    }
    if (!keepSelection) {
      setNumber(""); setQuery(""); setSearch("");
    }
    setNumbers([]); setNextPage(null); setPage(null); setLoading(shouldList); setError(false);
  }

  function chooseService(value: string) {
    setParent(value); setLoginId(undefined); changeInventory(value, false);
  }
  const selectable = numbers.some(item => item.number === number && (item.available || callerIdPicker));
  const dialogTitle = fixed ? `${selected?.name} phone connection` : callerIdMode ? "Caller ID number" : "Phone connection";
  const dialogDescription = callerIdMode
    ? "Choose the number staff will see as caller ID, including numbers assigned to inbound routes."
    : fixed && staffCallerId ? "Choose the caller ID the agent will see when you transfer a call."
    : fixed && !incoming ? "Choose how this service dials the callee."
    : fixed ? "Choose the number that receives incoming calls."
    : incoming ? "Choose a telephony service and a phone number." : "Choose the service that will dial this person.";
  const unavailable = number !== "" && !selectable && !loading && !error;
  const unchangedNumber = !loadNumbers && staffCallerId?.current?.type === "number" &&
    currentService === service && currentLogin === loginId && number === staffCallerId.current.number;
  const cannotSubmit = !service || (shouldList && !unchangedNumber && (!selectable || loading || error));
  function submit() {
    const choice = callerMode === "number" ? { type: callerMode, number } : callerMode === "incoming_number" ? { type: callerMode } : undefined;
    onSelect(service, shouldList ? number : undefined, choice, sip ? login?.id : undefined);
  }
  function chooseLogin(value: string) {
    const next = logins.find(item => item.id === value);
    if (!next && value !== "websocket") return;
    setLoginId(next?.id);
    changeInventory(next?.service ?? parent, true);
  }

  function chooseCallerMode(value: string) {
    setCallerMode(value === "unset" ? "" : value as "incoming_number" | "number");
    setNumber(""); setPage(null); setQuery(""); setSearch("");
  }

  function retry() {
    setAttempt(value => value + 1);
  }

  return <PhoneConnectionDialogView {...{ dialogTitle, dialogDescription, fixed, telnyx, parent, chooseService,
    chooseLogin, callerMode, chooseCallerMode, incomingNumber, callerIdMode, incoming, cannotSubmit, submit, onCancel }}
    eligible={eligible.map(({ key, name, provider }) => ({ key, name, provider }))}
    logins={logins.map(({ id, username }) => ({ id, username }))}
    connectionType={sip ? login?.id ?? "unavailable" : "websocket"} missingLogin={sip && !login}
    showCallerMode={Boolean(staffCallerId && service && (!fixed || incomingNumber))}
    inventory={shouldList && service ? {
      search, changeSearch: setSearch, query, unavailable, number, error, retry, loading,
      runSearch: () => { setQuery(search.trim()); setPage(null); setNumber(""); retry(); },
      resultsKey: JSON.stringify([service, query]),
      callerIdPicker: Boolean(callerIdPicker),
      numbers: numbers.map(item => ({
        id: item.id, name: item.name, number: item.number, available: item.available,
        selectable: Boolean(item.available || callerIdPicker), checked: number === item.number && selectable,
      })),
      chooseNumber: setNumber,
      checking: Boolean(number && page === null),
      loadMore: nextPage ? () => setPage(nextPage) : undefined,
    } : undefined} />;
}

type PhoneInventoryProps = {
  search: string;
  changeSearch: (value: string) => void;
  runSearch: () => void;
  resultsKey: string;
  query: string;
  unavailable: boolean;
  number: string;
  error: boolean;
  retry: () => void;
  callerIdPicker: boolean;
  numbers: Array<Pick<PhoneNumber, "id" | "name" | "number" | "available"> & { selectable: boolean; checked: boolean }>;
  chooseNumber: (number: string) => void;
  loading: boolean;
  checking: boolean;
  loadMore?: () => void;
};

export function PhoneConnectionDialogView({
  dialogTitle, dialogDescription, fixed, telnyx, eligible, parent, chooseService, connectionType,
  missingLogin, logins, chooseLogin, showCallerMode, callerMode, chooseCallerMode, incomingNumber,
  callerIdMode, incoming, inventory, cannotSubmit, submit, onCancel,
}: {
  dialogTitle: string;
  dialogDescription: string;
  fixed?: boolean;
  telnyx: boolean;
  eligible: Pick<NamedService, "key" | "name" | "provider">[];
  parent: string;
  chooseService: (value: string) => void;
  connectionType: string;
  missingLogin?: boolean;
  logins: { id: string; username: string }[];
  chooseLogin: (value: string) => void;
  showCallerMode: boolean;
  callerMode: string;
  chooseCallerMode: (value: string) => void;
  incomingNumber?: string;
  callerIdMode?: boolean;
  incoming: boolean;
  inventory?: PhoneInventoryProps;
  cannotSubmit: boolean;
  submit: () => void;
  onCancel: () => void;
}) {
  const serviceId = useId();
  return <Dialog open onOpenChange={(open) => !open && onCancel()}><DialogContent size="wide" className="flex max-h-[min(45rem,calc(100dvh-2rem))] flex-col gap-0 overflow-hidden p-0" onInteractOutside={(event) => { if (!eligible.length) event.preventDefault(); }} onEscapeKeyDown={(event) => { if (!eligible.length) event.preventDefault(); }}>
    <DialogHeader className="shrink-0 px-4 pt-4 sm:px-6 sm:pt-6">
      <DialogTitle>{dialogTitle}</DialogTitle>
      <DialogDescription>{dialogDescription}</DialogDescription>
    </DialogHeader>
    <div className="flex min-h-0 flex-col gap-3 overflow-y-auto p-4 pt-3 sm:gap-4 sm:p-6 sm:pt-4">
      {(!fixed || telnyx) && <div className={telnyx && !fixed ? "grid gap-3 min-[365px]:grid-cols-2" : "grid gap-3"}>
        {!fixed && <div className="grid min-w-0 gap-1.5">
          <label htmlFor={serviceId} className="shrink-0 text-sm font-medium">Telephony service</label>
          <Select value={parent} onValueChange={chooseService} disabled={!eligible.length || callerIdMode}>
            <SelectTrigger id={serviceId} className="w-full min-w-0"><SelectValue placeholder="Not configured" /></SelectTrigger>
            <SelectContent>
              {(["twilio", "telnyx"] as const).flatMap((provider) => {
                const choices = eligible.filter((item) => item.provider === provider);
                const name = provider === "twilio" ? "Twilio" : "Telnyx";
                return choices.length ? choices.map((item) => <SelectItem key={item.key} value={item.key}>{item.key === provider ? name : `${name} · ${item.name}`}</SelectItem>) : [<SelectItem key={provider} value={`unavailable-${provider}`} disabled>{name} · Not configured</SelectItem>];
              })}
            </SelectContent>
          </Select>
        </div>}
        {telnyx && <div className="grid min-w-0 gap-1.5">
          <label htmlFor={serviceId + "-type"} className="text-sm font-medium">Connection type</label>
          <Select value={connectionType} disabled={callerIdMode} onValueChange={chooseLogin}>
            <SelectTrigger id={serviceId + "-type"} className="w-full min-w-0"><SelectValue /></SelectTrigger>
            <SelectContent>
              <SelectItem value="websocket">WebSocket</SelectItem>
              {missingLogin && <SelectItem value="unavailable" disabled>SIP: Unavailable</SelectItem>}
              {logins.map(item => <SelectItem key={item.id} value={item.id}>SIP: {item.username}</SelectItem>)}
            </SelectContent>
          </Select>
        </div>}
      </div>}
      {missingLogin && <p role="alert" className="text-sm text-destructive">The saved SIP login is unavailable. Choose a new connection.</p>}
      {!eligible.length ? <p className="text-sm text-muted-foreground">Set up at least one telephony service to use Phone connections.</p> : <>
        {showCallerMode && <div className="space-y-2">
          <label id={serviceId + "-caller-label"} className="text-sm font-medium">Call from</label>
          <Select value={callerMode || "unset"} onValueChange={chooseCallerMode}>
            <SelectTrigger className="w-full" aria-labelledby={serviceId + "-caller-label"}><SelectValue /></SelectTrigger>
            <SelectContent>
              {!fixed && <SelectItem value="unset">Choose caller ID</SelectItem>}
              <SelectItem value="incoming_number" disabled={!incomingNumber}>{fixed && incomingNumber ? `Incoming number · ${incomingNumber}` : "Same as incoming number"}</SelectItem>
              <SelectItem value="number">Another number</SelectItem>
            </SelectContent>
          </Select>
        </div>}
        {inventory && <PhoneInventoryView {...inventory} />}
      </>}
    </div>
    <DialogFooter className="shrink-0 flex-row justify-end border-t px-4 py-3 sm:px-6 sm:py-4"><Button variant="outline" onClick={onCancel}>Cancel</Button>{eligible.length > 0 && <Button disabled={cannotSubmit} onClick={submit}>{callerIdMode ? "Use number" : incoming ? "Assign number" : "Use service"}</Button>}</DialogFooter>
  </DialogContent></Dialog>;
}

function PhoneInventoryView({ search, changeSearch, runSearch, resultsKey, query, unavailable, number, error,
  retry, callerIdPicker, numbers, chooseNumber, loading, checking, loadMore }: PhoneInventoryProps) {
  return <>
  <form className="flex gap-2" onSubmit={(event) => { event.preventDefault(); runSearch(); }}>
    <Input aria-label="Search phone numbers" placeholder="Phone number" value={search} onChange={(event) => changeSearch(event.target.value)} />
    <Button variant="outline" type="submit">Search</Button>
  </form>
  <div key={resultsKey} tabIndex={0} role="region" aria-label="Phone number results"
    className="min-h-12 overflow-y-auto overscroll-contain focus-visible:outline-ring [@media(max-height:32rem)]:shrink-0">
    {unavailable && <p role="status" className="py-2 text-sm text-muted-foreground">{number} isn’t available on this connection.</p>}
    {error ? <div role="alert" className="flex items-center justify-between gap-2 text-sm"><span>Couldn’t load phone numbers.</span><Button variant="outline" size="sm" onClick={retry}>Retry</Button></div> : <div role="radiogroup" aria-label={callerIdPicker ? "Caller ID number" : "Phone number"} className="divide-y divide-border">
      {numbers.map((item) => <div key={item.id}>
        <label className={`grid grid-cols-[auto_minmax(0,1fr)_auto] items-center gap-2 px-1 py-2 text-sm sm:grid-cols-[auto_minmax(0,1fr)_10rem_7rem] ${item.selectable ? "cursor-pointer" : "text-muted-foreground"}`}>
          <input type="radio" name={callerIdPicker ? "caller-id-number" : "assigned-number"} checked={item.checked} disabled={!item.selectable || loading} onChange={() => chooseNumber(item.number)} className="shrink-0 accent-primary" />
          <span className="min-w-0 font-medium sm:col-span-2 sm:grid sm:grid-cols-subgrid">
            {item.name !== item.number && <span className="block truncate">{item.name}</span>}
            <span className="whitespace-nowrap tabular-nums only:col-span-full">{item.number}</span>
          </span>
          {!item.available && <span className="max-w-20 text-right text-xs text-muted-foreground sm:max-w-none">{callerIdPicker ? "In use · selectable" : "In use"}</span>}
        </label>
      </div>)}
      {!loading && !unavailable && !numbers.length && <p className="py-3 text-sm text-muted-foreground">{query ? "No matching phone numbers." : "Please buy a phone number on the telephony platform."}</p>}
    </div>}
    {!loading && !error && !unavailable && numbers.length > 0 && !callerIdPicker && numbers.every((item) => !item.available) && <p className="text-sm text-muted-foreground">No phone numbers available for use. Please buy a phone number on the telephony platform</p>}
    {callerIdPicker && !loading && !error && numbers.length > 0 && <p className="text-xs text-muted-foreground">Numbers assigned to inbound routes stay selectable as caller ID.</p>}
    {loading && <p role="status" className="text-sm text-muted-foreground">{checking ? `Checking ${number}…` : "Loading numbers…"}</p>}
    {loadMore && !error && <Button variant="ghost" size="sm" className="mt-2 w-full" disabled={loading} onClick={loadMore}>Load more</Button>}
  </div>
  </>;
}
