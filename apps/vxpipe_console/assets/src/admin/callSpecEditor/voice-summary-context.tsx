import { createContext, useContext, useEffect, useMemo, useState, type ReactNode } from "react";
import { createVoiceSummariesClient, type OpenedVoiceSummaries, type VoiceSummaries, type VoiceSummary } from "./voice-summaries";
import type { EditorFetch } from "./editor-api";
import type { ParticipantKeys } from "./participant-renames";

export type VoiceSummariesStatus = "idle" | "loading" | "ready" | "error";
export type VoiceSummariesState = {
  status: VoiceSummariesStatus;
  summaries: VoiceSummaries;
  pendingFields?: ReadonlySet<string>;
  retry?: () => void;
  opened?: OpenedVoiceSummaries;
};

const emptySummaries: VoiceSummaries = {};

export const VoiceSummariesContext = createContext<VoiceSummariesState | null>(null);
export const OpenedParticipantKeys = createContext<ParticipantKeys | undefined>(undefined);

export function useVoiceSummary(fieldKey: string | undefined): VoiceSummaryResult {
  const state = useContext(VoiceSummariesContext);
  if (!state) return {};
  const affected = fieldKey && (!state.pendingFields || state.pendingFields.has(fieldKey));
  return {
    state: affected ? state.status : "ready",
    summary: fieldKey ? state.summaries[fieldKey] ?? undefined : undefined,
    retry: affected ? state.retry : undefined,
    opened: state.opened,
  };
}

type VoiceSummaryResult = {
  state?: VoiceSummariesStatus;
  summary?: VoiceSummary;
  retry?: () => void;
  opened?: OpenedVoiceSummaries;
};

export type VoiceSummaryTransport = { tenant: string; fetchImpl: EditorFetch };
type Props = VoiceSummaryTransport & { opened?: OpenedVoiceSummaries; children: ReactNode };

/** A new unsaved spec has no revision to query. */
export function VoiceSummariesProvider({ tenant, opened, fetchImpl, children }: Props) {
  const [attempt, setAttempt] = useState(0);
  const inline = opened?.summaries;
  const pendingFields = useMemo(() => inline && new Set(
    Object.keys(inline).filter((key) => inline[key] === null),
  ), [inline]);

  // A new snapshot owns a new request, even when reloading the same revision.
  const request = useMemo(() => opened && pendingFields?.size !== 0
    ? { tenant, opened, fetchImpl, pendingFields, attempt }
    : undefined, [tenant, opened, fetchImpl, pendingFields, attempt]);
  const [settled, setSettled] = useState<{ request: typeof request; state: VoiceSummariesState }>();
  useEffect(() => {
    if (!request) return;
    const controller = new AbortController();
    const { callSpecId, revision, summaries: inline } = request.opened;
    const client = createVoiceSummariesClient(request.tenant, request.fetchImpl);
    client.fetchSummaries(callSpecId, revision, controller.signal).then(
      (summaries) => {
        if (controller.signal.aborted) return;
        const merged = request.pendingFields
          ? { ...inline, ...Object.fromEntries(Array.from(request.pendingFields, (key) => [key, summaries[key] ?? null])) }
          : summaries;
        setSettled({ request, state: { status: "ready", summaries: merged } });
      },
      () => {
        if (controller.signal.aborted) return;
        setSettled({ request, state: {
          status: "error", summaries: inline ?? emptySummaries, pendingFields: request.pendingFields,
          retry: () => setAttempt((count) => count + 1),
        } });
      },
    );
    return () => controller.abort();
  }, [request]);
  const value: VoiceSummariesState = settled && settled.request === request
    ? settled.state
    : { status: request ? "loading" : "ready", summaries: inline ?? emptySummaries, pendingFields };
  return <VoiceSummariesContext value={opened ? { ...value, opened } : null}>{children}</VoiceSummariesContext>;
}
