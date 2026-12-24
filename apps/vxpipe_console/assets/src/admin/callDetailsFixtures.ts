import {
  createCallDetailsStore,
  type CallConsoleController,
  type CallDetailsSnapshot,
  type CallRecordingStatus,
  type LocalSessionSnapshot,
  type ParticipantConnection,
} from "@vxpipe/core";

import { dataRequestCallFixture } from "./dataRequestCallFixture";
import { keypadCallFixture } from "./keypadCallFixture";
import { calls, demoFlow, directoryItem } from "./callFixtures";
import type { CallSummary, FlowContext } from "./callTypes";
import type { CallDetailsPageState } from "./callDetailsTypes";
import { demoTenant } from "./flowFixtures";
import { callMetricsFixture } from "./callMetricsFixture";
import type { TenantContext } from "./flowTypes";

export type CallDetailsFixtureScenario =
  | "keypad-actions"
  | "data-request"
  | "data-request-live"
  | "data-request-rejected"
  | "ongoing"
  | "ended"
  | "recorded"
  | "recorded-exclusions"
  | "combined-gaps"
  | "recorded-incomplete"
  | "recording-unavailable"
  | "partial-archive"
  | "long-content"
  | "metrics"
  | "loading"
  | "unavailable"
  | "malformed-response";

const longTenant: TenantContext = {
  key: "tn_regional_delivery_customer_experience_operations_southeast_asia",
  name: "Regional delivery and customer experience operations — Southeast Asia",
};

const longFlow: FlowContext = {
  ...demoFlow,
  id: "international-delivery-rescheduling-and-customer-resolution",
  name: "International delivery rescheduling and customer resolution",
};

type DetailCall = CallSummary & { callerConnection?: ParticipantConnection };

function snapshot(
  selectedCall: DetailCall,
  completeness: "complete" | "incomplete" | "unconfirmed",
  content: "default" | "long" | "metrics" = "default",
  recording: CallRecordingStatus = { status: "not_requested" },
): CallDetailsSnapshot {
  const recorded = recording.status === "recorded";
  const ended = selectedCall.state === "ended" || selectedCall.state === "failed";
  const durationMs =
    selectedCall.startedAt && selectedCall.endedAt
      ? Date.parse(selectedCall.endedAt) - Date.parse(selectedCall.startedAt)
      : selectedCall.state === "running"
        ? 134_000
        : null;
  const occurredAt = (seconds: number) =>
    new Date(
      Date.parse(selectedCall.startedAt ?? selectedCall.createdAt) + seconds * 1_000,
    ).toISOString();
  return {
    schemaVersion: 1,
    call: {
      id: selectedCall.id,
      revision: 4,
      state: selectedCall.state,
      createdAt: selectedCall.createdAt,
      startedAt: selectedCall.startedAt,
      endedAt: selectedCall.endedAt,
      terminalReason: selectedCall.terminalReason,
      durationMs,
      recording,
    },
    incarnation:
      selectedCall.state === "prepared"
        ? null
        : { roomId: "room-demo-01", incarnationId: "run-demo-01" },
    participants: [
      {
        id: "caller",
        revision: 1,
        value: {
          id: "caller",
          name: "Caller",
          role: "caller",
          state: selectedCall.startedAt === null ? "inactive" : ended ? "left" : "listening",
          description: null,
          connection: "callerConnection" in selectedCall ? selectedCall.callerConnection : { kind: "webrtc" },
          capabilities: [
            { name: "Speech to text", provider: "Deepgram", model: "flux-general-en" },
          ],
          systemPrompt: null,
          transferPolicies: [],
          tools: [],
        },
      },
      {
        id: "assistant",
        revision: 2,
        value: {
          id: "assistant",
          name: "Assistant",
          role: "agent",
          state: selectedCall.startedAt === null ? "inactive" : ended ? "left" : "speaking",
          description: null,
          capabilities: [
            { name: "Language model", provider: "Google", model: "gemini-2.5-flash" },
            { name: "Text to speech", provider: "Deepgram", model: "aura-2-thalia-en" },
          ],
          systemPrompt:
            content === "long"
              ? "Help callers coordinate international delivery changes across multiple time zones, confirm every address and scheduling constraint, explain the available alternatives clearly, and obtain explicit confirmation before applying any change to the shipment."
              : "Help callers reschedule deliveries and confirm changes before applying them.",
          transferPolicies: [
            { name: "Support", description: "Transfer when a delivery change needs a teammate." },
          ],
          tools: [
            { name: "update_variables", description: "Update validated call variables." },
          ],
        },
      },
      ...(content === "metrics" ? [{
        id: "second-caller", revision: 1,
        value: { id: "second-caller", name: "Second participant", role: "human" as const, state: "left" as const,
          description: null, connection: { kind: "webrtc" as const },
          capabilities: [{ name: "Speech to text", provider: "Deepgram", model: "flux-general-en" }],
          systemPrompt: null, transferPolicies: [], tools: [] },
      }] : []),
    ],
    timeline: selectedCall.startedAt ? [
      ...["usage_observed", "agent_output_delivery_progressed", "agent_output_delivered",
        "agent_output_delivery_started", "participant_transcription_final",
        "participant_turn_started", "agent_turn_completed"].map((eventKind, index) => ({
        id: `technical-${index}`, revision: 1, sourceSequence: 20 + index,
        kind: "activity" as const, value: { id: `technical-${index}`, eventKind,
          occurredAt: occurredAt(recorded ? 2 + index : 11 + index), text: eventKind.replaceAll("_", " "), kind: "call" as const },
      })),
      {
        id: "activity-1",
        revision: 1,
        sourceSequence: 1,
        kind: "activity",
        value: {
          id: "activity-1",
          occurredAt: occurredAt(1),
          text: "Call connected",
          kind: "call",
        },
      },
      {
        id: "message-1",
        revision: 1,
        sourceSequence: 2,
        kind: "message",
        value: {
          id: "message-1",
          turnId: "turn-one",
          participantId: "caller",
          text: recorded ? "I would like to reschedule my delivery." : "I'd like to reschedule my delivery.",
          occurredAt: occurredAt(recorded ? 1 : 8),
          ...(recorded ? { recordingOffsetMs: 1000 } : {}),
          state: "final",
        },
      },
      {
        id: "tool-1",
        revision: 1,
        sourceSequence: 3,
        kind: "tool-call",
        value: {
          id: "tool-1",
          occurredAt: occurredAt(recorded ? 4 : 9),
          name: "update_variables",
          status: "completed",
          request: { delivery_date: "2026-09-18" },
          response: { updated: true },
          responseStatus: 200,
        },
      },
      {
        id: "message-2",
        revision: 1,
        sourceSequence: 4,
        kind: "message",
        value: {
          id: "message-2",
          participantId: "assistant",
          text:
            content === "long"
              ? "Tomorrow morning is available between 8:00 AM and 11:30 AM in the destination time zone. Before I confirm it, please verify that the receiving address, building access instructions, and contact telephone number are still correct for the courier."
              : "Tomorrow morning is available. Would you like me to confirm it?",
          occurredAt: occurredAt(recorded ? 5 : 10),
          ...(recorded ? { recordingOffsetMs: 5000 } : {}),
          state: selectedCall.state === "running" ? "streaming" : "final",
          ...(selectedCall.state === "running"
            ? { spokenRange: { start: 0, end: 34 } }
            : {}),
        },
      },
      {
        id: "event-1",
        revision: 1,
        sourceSequence: 5,
        kind: "protocol-event",
        value: {
          id: "event-1",
          protocol: "rtvi",
          type: "bot-ready",
          direction: "in",
          occurredAt: occurredAt(2),
          summary: "Agent ready",
          details: { version: "2.1.0" },
        },
      },
    ] : [],
    variables: {
      state: "available",
      value: {
        revision: 2,
        sections: {
          delivery: { revision: 2, value: { requested_date: "2026-09-18" } },
        },
      },
    },
    metrics: selectedCall.startedAt ? [
      {
        id: "metric-1",
        revision: 1,
        value: {
          label: "Call duration",
          value: durationMs,
          unit: "ms",
          source: "Call lifecycle",
          description: "Elapsed call duration",
          scope: { kind: "room" },
        },
      },
      ...(content === "metrics" ? callMetricsFixture() : [{
        id: "metric-2",
        revision: 1,
        value: {
          label: "TTFT",
          value: 284,
          unit: "ms",
          source: "LLM · local timing",
          description: "Model dispatch to first visible text",
          scope: {
            kind: "participant-capability" as const,
            participantId: "assistant",
            capability: "LLM",
          },
        },
      }]),
    ] : [],
    metricsAvailability: { state: "available" },
    completeness: {
      state: completeness,
      missingSequenceCount: completeness === "incomplete" ? 2 : 0,
      droppedLiveRecords: 0,
    },
  };
}

function liveController(
  details: ReturnType<typeof createCallDetailsStore>,
  call: CallSummary,
): CallConsoleController["live"] {
  let local: LocalSessionSnapshot = {
    connectionState: "connected",
    alignment: "word",
    microphone: "off",
    speakerMuted: false,
    inputDevice: "Built-in microphone",
    outputDevice: "System output",
    devices: {
      inputs: ["Built-in microphone", "USB headset"],
      outputs: ["System output", "USB headset"],
      outputSelection: true,
    },
  };
  const listeners = new Set<() => void>();
  let messageSequence = 0;
  const publish = (next: LocalSessionSnapshot) => {
    local = next;
    listeners.forEach((listener) => listener());
  };
  return {
    getSnapshot: () => local,
    subscribe(listener) {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    connect: async () => publish({ ...local, connectionState: "connected" }),
    disconnect: async () => publish({ ...local, connectionState: "ready" }),
    sendText: async (text) => {
      messageSequence += 1;
      details.apply({
        type: "timeline-upsert",
        callId: call.id,
        ...(details.getSnapshot().incarnation
          ? { incarnationId: details.getSnapshot().incarnation!.incarnationId }
          : {}),
        entity: {
          id: `composer-${messageSequence}`,
          revision: 1,
          sourceSequence: details.getSnapshot().timeline.length + messageSequence,
          kind: "message",
          value: {
            id: `composer-${messageSequence}`,
            participantId: "caller",
            text,
            occurredAt: new Date(
              Date.parse(call.startedAt ?? call.createdAt) + (12 + messageSequence) * 1_000,
            ).toISOString(),
            state: "final",
          },
        },
      });
    },
    setMicrophone: async (enabled) =>
      publish({ ...local, microphone: enabled ? "on" : "off" }),
    setSpeakerMuted: async (muted) =>
      publish({ ...local, speakerMuted: muted }),
    selectDevice: async (kind, id) =>
      publish({
        ...local,
        ...(kind === "input" ? { inputDevice: id } : { outputDevice: id }),
      }),
  };
}

function readyState(
  selectedCall: DetailCall,
  completeness: "complete" | "incomplete" | "unconfirmed",
  flow: FlowContext = demoFlow,
  tenant: TenantContext = demoTenant,
  content: "default" | "long" | "metrics" | "keypad-actions" | "data-request" | "data-request-rejected" = "default",
  recording: CallRecordingStatus = { status: "not_requested" },
): CallDetailsPageState {
  const base = snapshot(selectedCall, completeness, content === "long" || content === "metrics" ? content : "default", recording);
  const details = content === "keypad-actions" ? keypadCallFixture(base)
    : content === "data-request" || content === "data-request-rejected" ? dataRequestCallFixture(base, content === "data-request")
    : base;
  const store = createCallDetailsStore(details);
  const controller: CallConsoleController = {
    details: store,
    ...(selectedCall.state === "running"
      ? { live: liveController(store, selectedCall) }
      : {}),
  };
  return {
    status: "ready",
    tenant,
    flow,
    callId: details.call.id,
    flowRevision: selectedCall.flowRevision,
    controller,
    completeness,
  };
}

export function callDetailsFixture(
  scenario: CallDetailsFixtureScenario,
): CallDetailsPageState {
  if (scenario === "data-request-live") return readyState(calls[0], "unconfirmed", demoFlow, demoTenant, "data-request");
  if (scenario === "data-request" || scenario === "data-request-rejected")
    return readyState(calls[1], "complete", demoFlow, demoTenant, scenario);
  if (scenario === "keypad-actions") return readyState(calls[1], "complete", { ...demoFlow, name: "Reception" }, demoTenant, "keypad-actions");
  if (scenario === "combined-gaps") return readyState(calls[1], "incomplete", longFlow, longTenant, "default", { status: "recorded", coverage: "incomplete" });
  if (scenario === "ongoing") return readyState(calls[0], "unconfirmed");
  if (scenario === "ended") return readyState(calls[1], "complete");
  if (scenario === "recorded" || scenario === "recorded-exclusions" || scenario === "recorded-incomplete")
    return readyState({ ...calls[1], endedAt: "2026-09-16T08:00:12.000Z" }, "complete", demoFlow, demoTenant, "default", {
      status: "recorded",
      ...(scenario === "recorded-exclusions" && { coverage: "exclusions" as const }),
      ...(scenario === "recorded-incomplete" && { coverage: "incomplete" as const }),
    });
  if (scenario === "recording-unavailable")
    return readyState(calls[1], "complete", demoFlow, demoTenant, "default", {
      status: "unavailable",
      reason: "storage_unconfigured",
    });
  if (scenario === "metrics") return readyState(calls[1], "complete", demoFlow, demoTenant, "metrics");
  if (scenario === "partial-archive") return readyState(calls[1], "incomplete");
  if (scenario === "long-content") {
    return readyState(calls[0], "unconfirmed", longFlow, longTenant, "long");
  }

  const call = calls[0];
  const context = {
    tenant: demoTenant,
    flow: demoFlow,
    callId: call.id,
    flowRevision: call.flowRevision,
  };
  if (scenario === "loading") return { status: "loading", ...context };
  if (scenario === "unavailable") {
    return {
      status: "unavailable",
      ...context,
      message: "Call inspection is unavailable. Try again after storage is available.",
    };
  }
  return {
    status: "malformed",
    ...context,
    message: "The inspection response did not match the supported call-details schema.",
  };
}

export function callDetailsFixtureForCall(
  call: CallSummary,
  flow: FlowContext,
  tenant: TenantContext,
): CallDetailsPageState {
  const { phoneNumber, direction } = directoryItem(call);
  const callerConnection: ParticipantConnection | undefined = phoneNumber ? { kind: "phone", phoneNumber }
    : direction === "web" ? { kind: "webrtc" }
    : call.id === "018f271e-4f94-7209-a69c-3df2d1523a3f" ? { kind: "sip", sipUri: "sip:reader@library.example.test" }
    : undefined;
  return readyState({ ...call, callerConnection }, call.archiveState, flow, tenant);
}
