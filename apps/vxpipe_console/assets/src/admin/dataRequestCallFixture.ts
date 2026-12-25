import type { CallDetailsSnapshot, CallDetailsTimelineEntity, VariableSetter, VariableUpdate } from "@vxpipe/core";

export function dataRequestCallFixture(base: CallDetailsSnapshot, success: boolean, reschedule = true): CallDetailsSnapshot {
  const started = Date.parse(base.call.startedAt ?? base.call.createdAt);
  const at = (seconds: number) => new Date(started + seconds * 1000).toISOString();
  const timeline: CallDetailsTimelineEntity[] = [];
  function say(seconds: number, participantId: string, text: string) {
    const id = `message-${seconds}`;
    timeline.push({ kind: "message", id, revision: 1,
      value: { id, occurredAt: at(seconds), participantId, text, state: "final" } });
  }
  function record(id: string, seconds: number, text: string, update: VariableUpdate): VariableSetter {
    timeline.push({ kind: "activity", id, revision: update.globalRevision, value: {
      id, occurredAt: at(seconds), text, kind: "call", eventKind: "call_variables_updated", variableUpdate: update,
    } });
    return { source: update.source, eventId: update.eventId, conversationItemId: id };
  }

  say(2, "caller", "Can you check when my order will arrive?");
  timeline.push({ kind: "tool-call", id: "request", revision: 1, value: {
    id: "request", toolCallId: "lookup", occurredAt: at(4), participantId: "assistant",
    name: "data_request", status: "completed",
  } });
  say(5, "assistant", "Let me check the delivery details for you.");
  const response = record("response", 12, "Data request response", {
    source: "data_request", eventId: "received", globalRevision: 1, success,
    requestId: "84c6848e-dab5-4807-92e2-d38fb3b41cdb",
    changes: {
      crm_info: [{ path: ["acquired"], value: success }],
      delivery: success
        ? [{ path: ["order_number"], value: "DL-2048" }, { path: ["window"], value: "2 – 4 pm" }]
        : [{ path: ["reason"], value: "No order matches this number" }],
    },
  });
  say(14, "assistant", success
    ? "Your delivery is scheduled for this afternoon between two and four."
    : "I couldn’t find the order under this number. Can you give me the order number?");
  const edit = success && reschedule ? record("rescheduled", 18, "API update", {
    source: "api", eventId: "edited", globalRevision: 2,
    changes: { delivery: [{ path: ["window"], value: "3 – 5 pm" }] },
  }) : null;

  return {
    ...base,
    participants: base.participants.map(item => item.id === "assistant" ? { ...item, value: {
      ...item.value, name: "Intake", tools: [{ name: "data_request", description: "Check delivery details" }],
    } } : item),
    timeline,
    variables: { state: "available", value: { revision: edit ? 2 : 1, source: edit?.source ?? response.source,
      eventId: edit?.eventId ?? response.eventId,
      sections: {
        crm_info: { revision: 1, value: { acquired: success },
          properties: [{ path: ["acquired"], lastSetter: response }] },
        delivery: { revision: edit ? 2 : 1,
          value: success ? { order_number: "DL-2048", window: edit ? "3 – 5 pm" : "2 – 4 pm" } : { reason: "No order matches this number" },
          properties: [
            { path: ["order_number"], lastSetter: success ? response : null },
            { path: ["window"], lastSetter: edit ?? (success ? response : null) },
            { path: ["reason"], lastSetter: success ? null : response },
          ] },
      },
    } },
  };
}
