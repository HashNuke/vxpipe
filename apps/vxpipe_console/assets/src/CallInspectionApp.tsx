import { createCallLatencyLoader } from "./callLatencyApi";
import { useEffect, useState } from "react";
import {
  createCallDetailsController,
  createCallDetailsStore,
  type CallConsoleController,
  type CallDetailsController,
  type CallDetailsLoader,
} from "@vxpipe/core";
import { InspectionConsole } from "./InspectionConsole";

import { createCallInspectionLoader } from "./callInspection";

type LoadState =
  | { state: "loading" }
  | { state: "ready"; controller: CallConsoleController }
  | { state: "error"; message: string };

export function CallInspectionApp({
  tenantKey,
  callId,
  loader,
}: {
  tenantKey: string;
  callId: string;
  loader?: CallDetailsLoader;
}) {
  const [loadState, setLoadState] = useState<LoadState>({ state: "loading" });

  useEffect(() => {
    const source = loader ?? createCallInspectionLoader(tenantKey, callId);
    const abort = new AbortController();
    let history: CallDetailsController | undefined;
    setLoadState({ state: "loading" });

    void source.refresh(abort.signal).then(
      (snapshot) => {
        if (abort.signal.aborted) return;
        const store = createCallDetailsStore(snapshot);
        history = createCallDetailsController({ store, loader: source });
        setLoadState({
          state: "ready",
          controller: { details: history, history, latency: createCallLatencyLoader(tenantKey, callId) },
        });
      },
      (error: unknown) => {
        if (abort.signal.aborted) return;
        setLoadState({
          state: "error",
          message:
            error instanceof Error
              ? error.message
              : "Call inspection is unavailable.",
        });
      },
    );

    return () => {
      abort.abort();
      history?.dispose();
    };
  }, [tenantKey, callId, loader]);

  if (loadState.state !== "ready") return <CallInspectionView {...loadState} />;
  return <CallInspectionView state="ready" consoleView={
    <InspectionConsole tenantKey={tenantKey} controller={loadState.controller} theme="dark" maxHeight="calc(100dvh - 32px)" />
  } />;
}

export function CallInspectionView(props:
  | Exclude<LoadState, { state: "ready" }>
  | { state: "ready"; consoleView: React.ReactNode }
) {
  if (props.state === "loading") {
    return (
      <main className="vx-inspection-state" aria-busy="true">
        Loading call…
      </main>
    );
  }

  if (props.state === "error") {
    return (
      <main className="vx-inspection-state vx-inspection-error" role="alert">
        {props.message}
      </main>
    );
  }

  return props.consoleView;
}
