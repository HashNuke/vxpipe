import { useEffect, useId, useState } from "react";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
import { Button } from "../components/ui/button";
import { Input } from "../components/ui/input";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "../components/ui/select";
import type { NamedService, PhoneNumber, PhoneNumberLoader } from "./inspectorTypes";

import type { CallerId } from "./types";

export function PhoneConnectionDialog({ services, currentService, currentLogin, currentNumber, incoming, callerIdMode, staffCallerId, loadNumbers, onCancel, onSelect }: {
  services: NamedService[]; currentService: string; currentLogin?: string; currentNumber?: string; incoming: boolean; callerIdMode?: boolean; loadNumbers?: PhoneNumberLoader;
  staffCallerId?: { current?: CallerId; incomingNumber: (service: string) => string | undefined };
  onCancel: () => void; onSelect: (service: string, number?: string, callerId?: CallerId, loginId?: string) => void;
}) {
  const eligible = services.filter((service) => service.provider === "twilio" || service.provider === "telnyx");
  const previous = eligible.find(item => item.sip_credentials?.some(login => login.service === currentService && login.id === currentLogin));
  const initial = currentLogin === undefined ? eligible.find(item => item.key === currentService) : previous ?? eligible.find(item => item.provider === "telnyx");
  const [parent, setParent] = useState(initial?.key ?? (currentLogin === undefined ? eligible[0]?.key : undefined) ?? "");
  const [sip, setSip] = useState(currentLogin !== undefined);
  const [loginId, setLoginId] = useState(previous ? currentLogin : undefined);
  const selected = eligible.find(item => item.key === parent);
  const logins = selected?.sip_credentials ?? [];
  const login = logins.find(item => item.id === loginId);
  const service = sip ? login?.service ?? "" : parent;
  const telnyx = selected?.provider === "telnyx";
  const serviceId = useId();
  const [search, setSearch] = useState("");
  const [query, setQuery] = useState("");
  const [page, setPage] = useState<string | null>(null);
  const [attempt, setAttempt] = useState(0);
  const [numbers, setNumbers] = useState<PhoneNumber[]>([]);
  const [nextPage, setNextPage] = useState<string | null>(null);
  const [callerMode, setCallerMode] = useState<"incoming_number" | "number" | "">(
    staffCallerId?.current?.type ?? (staffCallerId?.incomingNumber(service) ? "incoming_number" : ""),
  );
  const [number, setNumber] = useState(staffCallerId?.current?.type === "number" ? staffCallerId.current.number : currentNumber ?? "");
  const callerIdPicker = callerIdMode || (staffCallerId && callerMode === "number");
  const shouldList = Boolean(incoming || callerIdPicker);
  const [loading, setLoading] = useState(Boolean(shouldList && service !== ""));
  const [error, setError] = useState(false);
  useEffect(() => {
    if (!shouldList || !service) return;
    const controller = new AbortController();
    setLoading(true); setError(false);
    if (page === null) setNumbers([]);
    if (!loadNumbers) { setError(true); setLoading(false); return; }
    loadNumbers(service, query, page, controller.signal).then((result) => {
      if (!controller.signal.aborted) {
        setNumbers((previous) => page === null ? result.numbers : [...previous, ...result.numbers.filter((item) => !previous.some((old) => old.id === item.id))]);
        setNextPage(result.nextPage); setLoading(false);
      }
    }).catch(() => { if (!controller.signal.aborted) { setError(true); setLoading(false); } });
    return () => controller.abort();
  }, [service, query, page, attempt, shouldList, loadNumbers]);
  function resetNumbers(value: string) {
    if (staffCallerId) setCallerMode(staffCallerId.incomingNumber(value) ? "incoming_number" : "");
    setNumbers([]); setNextPage(null); setPage(null); setNumber(""); setQuery(""); setSearch("");
    setLoading(false); setError(false);
  }
  function chooseService(value: string) {
    setParent(value); setSip(false); setLoginId(undefined); resetNumbers(value);
  }
  const selectable = callerIdPicker
    ? numbers.some((item) => item.number === number)
    : numbers.some((item) => item.number === number && item.available);
  const dialogTitle = callerIdMode ? "Caller ID number" : "Phone connection";
  const dialogDescription = callerIdMode
    ? "Choose the number staff will see as caller ID, including numbers assigned to inbound routes."
    : incoming ? "Choose a telephony service and a phone number." : "Choose the service that will dial this person.";
  const unchangedNumber = staffCallerId?.current?.type === "number" && currentService === service && number === staffCallerId.current.number;
  const cannotSubmit = !service || (shouldList && !unchangedNumber && (!selectable || loading || error));
  function submit() {
    const choice = callerMode === "number" ? { type: callerMode, number } : callerMode === "incoming_number" ? { type: callerMode } : undefined;
    onSelect(service, shouldList ? number : undefined, choice, sip ? login?.id : undefined);
  }
  return <Dialog open onOpenChange={(open) => !open && onCancel()}><DialogContent className="max-h-[calc(100dvh-2rem)] grid-cols-[minmax(0,1fr)] gap-3 overflow-y-auto p-4 sm:gap-4 sm:max-w-lg sm:p-6" onInteractOutside={(event) => { if (!eligible.length) event.preventDefault(); }} onEscapeKeyDown={(event) => { if (!eligible.length) event.preventDefault(); }}>
    <DialogHeader><DialogTitle>{dialogTitle}</DialogTitle><DialogDescription>{dialogDescription}</DialogDescription></DialogHeader>
    <div className={telnyx ? "grid gap-3 min-[365px]:grid-cols-2" : "grid gap-3"}>
    <div className="grid min-w-0 gap-1.5">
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
    </div>
    {telnyx && <div className="grid min-w-0 gap-1.5">
      <label htmlFor={serviceId + "-type"} className="text-sm font-medium">Connection type</label>
      <Select value={sip ? "sip" : "call_control"} disabled={callerIdMode} onValueChange={value => {
        setSip(value === "sip"); setLoginId(undefined); resetNumbers(value === "sip" ? "" : parent);
      }}>
        <SelectTrigger id={serviceId + "-type"} className="w-full"><SelectValue /></SelectTrigger>
        <SelectContent><SelectItem value="call_control">Call Control</SelectItem><SelectItem value="sip">SIP</SelectItem></SelectContent>
      </Select>
    </div>}
    </div>
    {sip && <div className="grid min-w-0 gap-1.5">
      <label htmlFor={serviceId + "-sip"} className="text-sm font-medium">SIP credentials</label>
      <Select value={login?.id ?? ""} disabled={callerIdMode || !logins.length} onValueChange={value => {
        setLoginId(value); resetNumbers(logins.find(item => item.id === value)?.service ?? "");
      }}>
        <SelectTrigger id={serviceId + "-sip"} className="w-full min-w-0"><SelectValue placeholder="Choose a saved login" /></SelectTrigger>
        <SelectContent>{logins.map(item => <SelectItem key={item.id} value={item.id}>{item.username}</SelectItem>)}</SelectContent>
      </Select>
      {!login && currentLogin !== undefined && !previous && <p role="alert" className="text-sm text-destructive">The saved SIP login is unavailable. Choose a new connection.</p>}
      {!logins.length && <p className="text-sm text-muted-foreground">No SIP logins for this connection. Manage Telnyx credentials in Services.</p>}
    </div>}
    {!eligible.length ? <p className="text-sm text-muted-foreground">Set up at least one telephony service to use Phone connections.</p> : <>
      {staffCallerId && service && <div className="space-y-2">
        <label id={serviceId + "-caller-label"} className="text-sm font-medium">Call from</label>
        <Select value={callerMode || "unset"} onValueChange={(value) => { setCallerMode(value === "unset" ? "" : value as "incoming_number" | "number"); setNumber(""); setPage(null); setQuery(""); setSearch(""); }}>
          <SelectTrigger className="w-full" aria-labelledby={serviceId + "-caller-label"}><SelectValue /></SelectTrigger>
          <SelectContent>
            <SelectItem value="unset">Choose caller ID</SelectItem>
            <SelectItem value="incoming_number" disabled={!staffCallerId.incomingNumber(service)}>Same as incoming number</SelectItem>
            <SelectItem value="number">Another number</SelectItem>
          </SelectContent>
        </Select>
      </div>}
      {shouldList && service && <>
        <form className="flex gap-2" onSubmit={(event) => { event.preventDefault(); setQuery(search.trim()); setPage(null); setNumber(""); setAttempt((value) => value + 1); }}>
          <Input aria-label="Search phone numbers" placeholder="Search phone numbers" value={search} onChange={(event) => setSearch(event.target.value)} />
          <Button variant="outline" type="submit">Search</Button>
        </form>
        {error ? <div role="alert" className="flex items-center justify-between gap-2 text-sm"><span>Couldn’t load phone numbers.</span><Button variant="outline" size="sm" onClick={() => setAttempt((value) => value + 1)}>Retry</Button></div> : <div role="radiogroup" aria-label={callerIdPicker ? "Caller ID number" : "Phone number"} className="max-h-64 overflow-y-auto divide-y divide-border">
          {numbers.map((item) => <div key={item.id}>
            <label className={`flex items-center gap-2 px-1 py-2 text-sm ${item.available || callerIdPicker ? "cursor-pointer" : "text-muted-foreground"}`}>
              <input type="radio" name={callerIdPicker ? "caller-id-number" : "assigned-number"} checked={number === item.number} disabled={(!callerIdPicker && !item.available) || loading} onChange={() => setNumber(item.number)} className="shrink-0 accent-primary" />
              <span className="min-w-0 flex-1 font-medium">
                {item.name !== item.number && <><span className="block truncate sm:inline">{item.name}</span><span className="hidden sm:inline"> · </span></>}
                <span className="whitespace-nowrap">{item.number}</span>
              </span>
              {!item.available && <span className="shrink-0 text-xs text-muted-foreground">{callerIdPicker ? "In use · selectable" : "In use"}</span>}
            </label>
          </div>)}
          {!loading && !numbers.length && <p className="py-3 text-sm text-muted-foreground">{query ? "No matching phone numbers." : "Please buy a phone number on the telephony platform."}</p>}
        </div>}
        {!loading && !error && numbers.length > 0 && !callerIdPicker && numbers.every((item) => !item.available) && <p className="text-sm text-muted-foreground">No phone numbers available for use. Please buy a phone number on the telephony platform</p>}
        {callerIdPicker && !loading && !error && numbers.length > 0 && <p className="text-xs text-muted-foreground">Numbers assigned to inbound routes stay selectable as caller ID.</p>}
        {loading && <p role="status" className="text-sm text-muted-foreground">Loading numbers…</p>}
        {nextPage && !error && <Button variant="ghost" size="sm" disabled={loading} onClick={() => setPage(nextPage)}>Load more</Button>}
      </>}
    </>}
    <DialogFooter className="flex-row justify-end"><Button variant="outline" onClick={onCancel}>Cancel</Button>{eligible.length > 0 && <Button disabled={cannotSubmit} onClick={submit}>{callerIdMode ? "Use number" : incoming ? "Assign number" : "Use service"}</Button>}</DialogFooter>
  </DialogContent></Dialog>;
}
