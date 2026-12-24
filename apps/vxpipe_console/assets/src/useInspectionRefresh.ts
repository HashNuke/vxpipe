import { useEffect, useRef, useState } from "react";
import type { CallConsoleController } from "@vxpipe/core";
import { observeCall, type ObserverEvent } from "./observeCall";

type Failure = Pick<CallConsoleController, "details" | "history">;

/** Both operator routes reauthorize through their existing snapshot loader. */
export function useInspectionRefresh({ details, history }: CallConsoleController, tenantKey?: string) {
  const [failures, setFailures] = useState<Failure[]>([]);
  const [stale, setStale] = useState<CallConsoleController["details"]>();
  const retry = useRef<(() => void) | null>(null);

  useEffect(() => {
    if (!history) return;
    const matches = (item: Failure) => item.details === details && item.history === history;
    let current = true;
    let pending = false;
    let queued = false;
    let connected = false;
    let offline = false;
    let join = 0;
    const wasActive = !["ended", "failed"].includes(details.getSnapshot().call.state);
    let generation = 0;
    let close: (() => void) | undefined;
    let timer: number | undefined;
    let remainingFinalChecks = 3;

    function stop() {
      generation++;
      close?.();
      close = undefined;
      connected = queued = false;
      window.clearTimeout(timer);
    }

    function fail() {
      stop();
      setFailures(items => items.some(matches) ? items : [...items, { history, details }]);
    }

    function schedule() {
      window.clearTimeout(timer);
      const { call, audioQuality, completeness } = details.getSnapshot();
      if (call.state === "ended" || call.state === "failed") {
        stop();
        setStale(undefined);
        const pendingQuality = audioQuality?.legs.some(leg => leg.inbound?.final === false || leg.outbound?.final === false);
        const recentEnd = call.endedAt && Math.abs(Date.now() - Date.parse(call.endedAt)) < 15_000;
        const awaitingFirst = recentEnd && !audioQuality?.legs.length;
        const closing = wasActive && completeness.state === "unconfirmed";
        if ((!closing && !pendingQuality && !awaitingFirst) || remainingFinalChecks === 0) return;
        remainingFinalChecks--;
        timer = window.setTimeout(refresh, 3_000);
        return;
      }
      if (!close && tenantKey) {
        const subscription = generation;
        close = observeCall(tenantKey, call.id, (event: ObserverEvent) => {
          if (!current || generation !== subscription) return;
          if (event === "revoked") return fail();
          if (event === "offline") {
            if (offline) return;
            offline = true;
            connected = false;
            setStale(details);
            schedule();
            return;
          }
          if (event === "joined") { join++; connected = true; offline = false; }
          void refresh();
        });
      }
      if (!connected) timer = window.setTimeout(refresh, 10_000);
    }

    async function refresh() {
      if (!current || !history || document.hidden || !navigator.onLine) return;
      if (pending) { queued = true; return; }
      const version = generation;
      const joined = join;
      pending = true;
      window.clearTimeout(timer);
      try {
        await history.refresh();
        if (!current || version !== generation) return;
        if (joined === join && connected) setStale(undefined);
        setFailures(items => items.some(matches) ? items.filter(item => !matches(item)) : items);
        if (!queued) schedule();
      } catch (error) {
        if (!current || version !== generation) return;
        if (error instanceof TypeError && close) {
          setStale(details);
          timer = window.setTimeout(refresh, 10_000);
        } else {
          fail();
        }
      } finally {
        pending = false;
        if (queued) {
          queued = false;
          void refresh();
        }
      }
    }

    retry.current = refresh;
    schedule();
    window.addEventListener("online", refresh);
    document.addEventListener("visibilitychange", refresh);
    return () => {
      current = false;
      stop();
      retry.current = null;
      window.removeEventListener("online", refresh);
      document.removeEventListener("visibilitychange", refresh);
    };
  }, [details, history, tenantKey]);

  const unavailable = failures.some(item => item.history === history && item.details === details);
  return { retry: unavailable ? () => retry.current?.() : null, reconnecting: stale === details };
}
