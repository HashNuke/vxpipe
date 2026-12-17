import { useState } from "react";
import { ArrowUpRight, PhoneIncoming, PhoneOutgoing } from "lucide-react";
import { CallStateBadge } from "../CallStateBadge";

import { calls, type SampleCall } from "./sampleCalls";
const grid =
  "grid grid-cols-[minmax(0,1.1fr)_minmax(0,1fr)] items-start gap-3 px-2 py-4 sm:px-4 lg:grid-cols-[minmax(190px,1fr)_minmax(165px,1fr)_100px_175px_18px]";

export function SipCalls({ onSelect }: { onSelect: (call: SampleCall) => void }) {
  const [flow, setFlow] = useState("");

  return (
    <main className="mx-auto w-full max-w-[1600px] px-4 pb-6 sm:px-6">
      <header className="mb-4 flex items-center justify-between gap-3">
        <h1>Calls</h1>
        <select
          aria-label="Filter by flow"
          className="max-w-[65%] rounded-md border bg-background px-3 py-2 text-sm sm:w-64"
          value={flow}
          onChange={(event) => setFlow(event.target.value)}
        >
          <option value="">All flows</option>
          {[...new Set(calls.map((call) => call.flow))].map((name) => (
            <option key={name}>{name}</option>
          ))}
        </select>
      </header>
      <div
        className={grid + " border-y font-mono text-xs font-bold uppercase tracking-wider text-muted-foreground"}
      >
        <span>Caller / destination</span>
        <span>Call info</span>
        <span className="hidden lg:block">State</span>
        <span className="hidden lg:block">Time (UTC)</span>
      </div>
      {calls
        .filter((call) => !flow || flow === call.flow)
        .map((call) => {
          const Icon = call.incoming ? PhoneIncoming : PhoneOutgoing;
          return (
            <button
              key={call.id}
              onClick={() => onSelect(call)}
              className={grid + " w-full border-b text-left text-sm hover:bg-muted"}
            >
              <span className="flex items-start gap-2">
                <Icon
                  role="img"
                  aria-label={call.incoming ? "Incoming call" : "Outgoing call"}
                  className={
                    "mt-0.5 size-4 shrink-0 " +
                    (call.incoming ? "text-[var(--admin-green)]" : "text-[var(--admin-blue)]")
                  }
                />
                <span>
                  <span className="flex flex-wrap items-center gap-2">
                    <strong className="font-mono">{call.remote}</strong>
                    <span className="rounded border px-1 text-[10px] font-medium text-muted-foreground">SIP</span>
                  </span>
                  <span className="mt-1 block text-xs text-muted-foreground">
                    {call.incoming ? "To " : "From "}
                    {call.local}
                  </span>
                </span>
              </span>
              <span>
                {call.flow} <span className="text-xs text-muted-foreground">v3</span>
                <code className="mt-1 block text-xs text-muted-foreground">{call.id}</code>
              </span>
              <span>
                <CallStateBadge state="ended" />
              </span>
              <span className="tabular-nums">
                Dec 17, 2026 {call.time}
                <span className="mt-1 block text-xs text-muted-foreground">
                  {call.seconds >= 60 && Math.floor(call.seconds / 60) + "m "}
                  {call.seconds % 60}s
                </span>
              </span>
              <ArrowUpRight size={16} className="hidden text-muted-foreground lg:block" />
            </button>
          );
        })}
    </main>
  );
}
