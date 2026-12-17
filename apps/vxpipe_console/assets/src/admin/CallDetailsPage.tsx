import { useSyncExternalStore, type ReactNode } from "react";
import type { CallDetailsReader } from "@vxpipe/core";
import type { CallConsoleProps, HistoryFilters } from "@vxpipe/react";
import { AlertTriangle } from "lucide-react";

import { InspectionConsole } from "../InspectionConsole";
import { AdminShell } from "./AdminShell";
import { CallDetailsConsoleHeader } from "./CallDetailsConsoleHeader";
import { CallIdentity } from "./CallIdentity";
import { CallRecording } from "./CallRecording";
import { CallDetailsSkeleton } from "./CallDetailsSkeleton";
import type { CallDetailsPageState } from "./callDetailsTypes";
import { PageNotice } from "./PageNotice";

export function CallDetailsPage({
  state,
  theme = "dark",
  contextHref = (path) => path,
  renderNavigationHeader,
  initialTab = "chat",
  initialHistoryFilters,
  audioQuality,
}: {
  state: CallDetailsPageState;
  theme?: "dark" | "light";
  contextHref?: (path: string) => string;
  renderNavigationHeader?: (state: CallDetailsPageState) => ReactNode;
  initialHistoryFilters?: Partial<HistoryFilters>;
  initialTab?: CallConsoleProps["initialTab"];
  audioQuality?: CallConsoleProps["audioQuality"];
}) {
  const flowLabel = state.flow
    ? state.flow.name ?? state.flow.id
    : null;
  const header = renderNavigationHeader?.(state) ?? (
    <CallDetailsConsoleHeader
      breadcrumbs={[
        { label: "Tenants", href: contextHref("/admin") },
        {
          label: state.tenant.name ?? state.tenant.key,
          href: contextHref(`/admin/tenants/${encodeURIComponent(state.tenant.key)}/flows`),
        },
        ...(state.flow && flowLabel
          ? [{
              label: flowLabel,
              href: contextHref(`/admin/tenants/${encodeURIComponent(state.tenant.key)}/calls?flow_id=${encodeURIComponent(state.flow.id)}`),
            }]
          : []),
      ]}
    />
  );
  const callIdentity = (
    <CallIdentity
      callId={state.callId}
      flowRevision={state.flowRevision}
    />
  );
  const callContext = (
    <div className="flex min-w-0 flex-wrap items-center gap-x-3 gap-y-1">
      {callIdentity}
      {state.status === "ready" ? (
        <CallRecording
          tenantKey={state.tenant.key}
          callId={state.callId}
          controller={state.controller}
        />
      ) : null}
      {state.status === "ready" && <PartialHistory details={state.controller.details} />}
    </div>
  );

  if (state.status === "ready") {
    return (
      <AdminShell showHeader={false} theme={theme}>
        <main className="h-dvh w-full overflow-hidden">
          <h1 className="sr-only">Call details</h1>
          <InspectionConsole
            controller={state.controller}
            timeZone={state.tenant.timezone ?? "UTC"}
            initialHistoryFilters={initialHistoryFilters}
            audioQuality={audioQuality}
            initialTab={initialTab}
            header={header}
            headerContext={callContext}
            layout="fill"
            theme={theme}
          />
        </main>
      </AdminShell>
    );
  }

  return (
    <AdminShell showHeader={false} theme={theme}>
      <main
        aria-busy={state.status === "loading" ? "true" : undefined}
        className="w-full"
      >
        <h1 className="sr-only">Call details</h1>
        <div className="bg-[var(--admin-panel)] px-4 py-1 text-[var(--admin-muted)]">{header}</div>
        <div className="px-4 py-3">
          <div className="mb-4">{callIdentity}</div>
          {state.status === "loading" ? <CallDetailsSkeleton /> : null}
          {state.status === "unavailable" ? (
            <PageNotice kind="unavailable" message={state.message} title="Call unavailable" />
          ) : null}
          {state.status === "malformed" ? (
            <PageNotice
              kind="unavailable"
              message={state.message}
              title="Call data could not be read"
            />
          ) : null}
        </div>
      </main>
    </AdminShell>
  );
}


function PartialHistory({ details }: { details: CallDetailsReader }) {
  const incomplete = useSyncExternalStore(
    details.subscribe,
    () => details.getSnapshot().completeness.state === "incomplete",
  );
  if (!incomplete) return null;
  return <span
    className="inline-flex shrink-0 items-center gap-1 text-[var(--admin-amber)]"
    role="status"
    title="This call history may be incomplete."
  >
    <AlertTriangle aria-hidden="true" className="size-3" />
    Partial history
  </span>;
}
