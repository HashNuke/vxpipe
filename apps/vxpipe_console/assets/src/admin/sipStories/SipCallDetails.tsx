import { useMemo } from "react";
import { ArrowLeft } from "lucide-react";
import { createCallDetailsStore } from "@vxpipe/core";
import { CallDetailsPage } from "../CallDetailsPage";
import type { SampleCall } from "./sampleCalls";

function sampleDetails(call: SampleCall) {
  const startedAt = "2026-12-17T" + call.time + ".000Z";
  const at = (seconds: number) => new Date(Date.parse(startedAt) + seconds * 1000).toISOString();
  const turns = call.incoming
    ? ["How can I help you today?", "What time does the library close?", "We close at six today."]
    : ["Hello, this is the library calling about your account.", "Thanks for calling back."];
  return createCallDetailsStore({
    schemaVersion: 1,
    call: {
      id: call.id,
      revision: 1,
      state: "ended",
      createdAt: startedAt,
      startedAt,
      endedAt: at(call.seconds),
      terminalReason: null,
      durationMs: call.seconds * 1000,
    },
    incarnation: { roomId: "sample-room", incarnationId: call.id },
    participants: (["caller", "agent"] as const).map((role) => ({
      id: role,
      revision: 1,
      value: {
        id: role,
        name: role === "caller" ? call.remote : call.local,
        role,
        state: "left",
        description: null,
        capabilities: [],
        systemPrompt: null,
        tools: [],
        transferPolicies: [],
      },
    })),
    timeline: turns.map((text, i) => ({
      id: String(i),
      revision: 1,
      sourceSequence: i + 1,
      kind: "message",
      value: {
        id: String(i),
        participantId: i % 2 ? "caller" : "agent",
        text,
        occurredAt: at(i * 5 + 1),
        state: "final",
      },
    })),
    variables: { state: "unavailable", reason: "not-captured" },
    metrics: [],
    metricsAvailability: { state: "unavailable", reason: "not-loaded" },
    completeness: { state: "complete", missingSequenceCount: 0, droppedLiveRecords: 0 },
  });
}

export function SipCallDetails({
  call,
  onBack,
  qualityFirst,
}: {
  call: SampleCall;
  onBack: () => void;
  qualityFirst: boolean;
}) {
  const controller = useMemo(() => ({ details: sampleDetails(call) }), [call]);
  return (
    <CallDetailsPage
      state={{
        status: "ready",
        controller,
        tenant: { key: "library", name: "City Library", timezone: "UTC" },
        flow: { id: "library", name: call.flow },
        flowRevision: 3,
        callId: call.id,
        completeness: "complete",
      }}
      renderNavigationHeader={() => (
        <div className="flex flex-wrap items-center gap-3 text-sm">
          <button className="flex items-center gap-1" onClick={onBack}>
            <ArrowLeft size={14} /> Calls
          </button>
          <span>{call.flow} · Sample data</span>
        </div>
      )}
      initialTab={qualityFirst ? "audioQuality" : "chat"}
      audioQuality={{
        callId: call.id,
        legs: [
          {
            id: "sip",
            label: call.incoming ? call.remote + " → " + call.local : call.local + " → " + call.remote,
            codec: "Asterisk · SIP · PCMU · 8 kHz",
            inbound: { observation: "Local", coverageMs: 20000, expected: 1000, missing: 4, jitterMs: 4, packetLossPercent: 0.4, peakJitterMs: 24, underruns: 2, missingAudioMs: 60 },
            outbound: { observation: "Remote", partial: true, coverageMs: 20000, expected: 1000, missing: 1, jitterMs: 3, packetLossPercent: 0.1, peakJitterMs: 9 },
          },
        ],
      }}
    />
  );
}
