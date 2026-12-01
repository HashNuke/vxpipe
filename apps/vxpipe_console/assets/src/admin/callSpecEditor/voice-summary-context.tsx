import { createContext, useContext, useEffect, useState, type ReactNode } from "react";
import { createVoiceSummariesClient, type VoiceSummaries, type VoiceSummary } from "./voice-summaries";
import type { EditorFetch } from "./editor-api";
import type { ParticipantKeys } from "./participant-renames";

export type VoiceSummariesStatus = "idle" | "loading" | "ready" | "error";
export type VoiceSummariesState = { status: VoiceSummariesStatus; summaries: VoiceSummaries; retry?: () => void };

const idle: VoiceSummariesState = { status: "idle", summaries: {} };

export const VoiceSummariesContext = createContext<VoiceSummariesState | null>(null);
export const OpenedParticipantKeys = createContext<ParticipantKeys | undefined>(undefined);

export function useVoiceSummary(fieldKey: string | undefined): { state?: VoiceSummariesStatus; summary?: VoiceSummary; retry?: () => void } {
  const state = useContext(VoiceSummariesContext);
  if (!state) return {};
  return { state: state.status, summary: (fieldKey && state.summaries[fieldKey]) || undefined, retry: state.retry };
}

type Props = {
  tenant: string;
  callSpecId?: string;
  revision?: number;
  fetchImpl: EditorFetch;
  children: ReactNode;
};

/** A new unsaved spec has no revision to query. */
export function VoiceSummariesProvider({ tenant, callSpecId, revision, fetchImpl, children }: Props) {
  const [state, setState] = useState<VoiceSummariesState>(idle);
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    if (!callSpecId || revision === undefined) {
      setState(idle);
      return;
    }
    const controller = new AbortController();
    setState({ status: "loading", summaries: {} });
    const client = createVoiceSummariesClient(tenant, fetchImpl);
    client.fetchSummaries(callSpecId, revision, controller.signal).then(
      (summaries) => { if (!controller.signal.aborted) setState({ status: "ready", summaries }); },
      () => { if (!controller.signal.aborted) setState({ status: "error", summaries: {} }); },
    );
    return () => controller.abort();
  }, [tenant, callSpecId, revision, fetchImpl, attempt]);
  const value: VoiceSummariesState =
    state.status === "error" ? { ...state, retry: () => setAttempt((count) => count + 1) } : state;
  return <VoiceSummariesContext value={callSpecId && revision !== undefined ? value : null}>{children}</VoiceSummariesContext>;
}
