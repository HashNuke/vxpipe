import { useEffect, useRef, useState } from "react";
import type { CallConsoleController } from "@vxpipe/core";

type Failure = Pick<CallConsoleController, "details" | "history">;

/** Both operator routes reauthorize through their existing snapshot loader. */
export function useInspectionRefresh({ details, history }: CallConsoleController) {
  const [failures, setFailures] = useState<Failure[]>([]);
  const retry = useRef<(() => void) | null>(null);

  useEffect(() => {
    if (!history) return;
    const matches = (item: Failure) => item.details === details && item.history === history;
    let current = true;
    let pending = false;
    let timer: number | undefined;

    let remainingFinalChecks = 3;

    function schedule() {
      window.clearTimeout(timer);
      if (document.hidden || !navigator.onLine) return;
      const { call, audioQuality } = details.getSnapshot();
      if (call.state === "ended" || call.state === "failed") {
        const pending = audioQuality?.legs.some(leg => leg.inbound?.final === false || leg.outbound?.final === false);
        const recentEnd = call.endedAt && Math.abs(Date.now() - Date.parse(call.endedAt)) < 15_000;
        const awaitingFirst = recentEnd && !audioQuality?.legs.length;
        if ((!pending && !awaitingFirst) || remainingFinalChecks === 0) return;
        remainingFinalChecks--;
        timer = window.setTimeout(refresh, 3_000);
      } else {
        timer = window.setTimeout(refresh, 10_000);
      }
    }

    const refresh = async () => {
      if (!current || pending || document.hidden) return;
      pending = true;
      window.clearTimeout(timer);
      try {
        await history.refresh();
        if (current) {
          setFailures(items => items.some(matches) ? items.filter(item => !matches(item)) : items);
          schedule();
        }
      } catch {
        // A new snapshot may be denied even if this tab previously had access.
        if (current) setFailures(items => items.some(matches) ? items : [...items, { history, details }]);
      } finally {
        pending = false;
      }
    };

    retry.current = refresh;
    schedule();
    window.addEventListener("online", refresh);
    document.addEventListener("visibilitychange", refresh);
    return () => {
      current = false;
      retry.current = null;
      window.clearTimeout(timer);
      window.removeEventListener("online", refresh);
      document.removeEventListener("visibilitychange", refresh);
    };
  }, [details, history]);

  const unavailable = failures.some(item => item.history === history && item.details === details);
  return unavailable ? () => retry.current?.() : null;
}
