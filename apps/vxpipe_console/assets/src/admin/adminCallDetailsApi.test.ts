import { expect, test } from "vitest";

import { parseAdminCallDetails } from "./adminCallDetailsApi";

export const adminCallDetailsResponse = (state: "running" | "ended" = "running") => ({
  tenant: { key: "AAAAAAAAAAAAAAAA", name: "Example tenant", timezone: "Asia/Kolkata" },
  flow: { id: "delivery-rescheduling", name: "Delivery rescheduling" },
  flow_revision: 3,
  inspection: {
    schema_version: 1,
    call: {
      id: "call-public-id",
      revision: state === "running" ? 3 : 4,
      state,
      created_at: "2026-09-17T02:20:00Z",
      started_at: "2026-09-17T02:20:03Z",
      ended_at: state === "ended" ? "2026-09-17T02:22:17Z" : null,
      terminal_reason: state === "ended" ? "completed" : null,
      duration_ms: state === "ended" ? 134_000 : null,
    },
    incarnation: { room_id: "room-1", incarnation_id: "incarnation-1" },
    participants: [],
    timeline: [],
    variables: { state: "unavailable", reason: "not-captured" },
    metrics: [],
    metrics_availability: { state: "unavailable", reason: "not-loaded" },
    completeness: {
      state: state === "ended" ? "complete" : "unconfirmed",
      missing_sequence_count: 0,
      dropped_live_records: 0,
    },
  },
});

test("validates call details context and inspection snapshot", () => {
  const parsed = parseAdminCallDetails(adminCallDetailsResponse());

  expect(parsed.tenant).toEqual({ key: "AAAAAAAAAAAAAAAA", name: "Example tenant", timezone: "Asia/Kolkata" });
  expect(parsed.flow).toEqual({
    id: "delivery-rescheduling",
    name: "Delivery rescheduling",
  });
  expect(parsed.flowRevision).toBe(3);
  expect(parsed.snapshot.call.id).toBe("call-public-id");
  expect(parsed.snapshot.completeness.state).toBe("unconfirmed");
});

test("rejects malformed context and inspection data", () => {
  const valid = adminCallDetailsResponse();

  expect(() => parseAdminCallDetails({ ...valid, flow_revision: 0 })).toThrow(
    "Invalid admin call details response",
  );
  expect(() =>
    parseAdminCallDetails({
      ...valid,
      inspection: {
        ...valid.inspection,
        call: { ...valid.inspection.call, state: "administrative" },
      },
    }),
  ).toThrow();
});

test("passes the call recording status through to the snapshot", () => {
  const valid = adminCallDetailsResponse();
  const recorded = parseAdminCallDetails({
    ...valid,
    inspection: {
      ...valid.inspection,
      call: { ...valid.inspection.call, recording: "recorded" },
    },
  });
  expect(recorded.snapshot.call.recording).toEqual({ status: "recorded" });
  expect(parseAdminCallDetails(valid).snapshot.call.recording).toEqual({
    status: "not_requested",
  });
});

test("parses measured streams, preserving unavailable loss and separating epochs", () => {
  const valid = adminCallDetailsResponse();
  const stream = { leg_id:"leg", stream_epoch:"a", participant_id:"caller", transport:"sip",
    direction:"inbound", codec:"pcmu", observation:"local", duration_ms:1200,
    expected:60, missing:1, jitter_ms:2, peak_jitter_ms:3, underruns:null, missing_audio_ms:null,
    buffer:null, partial:false, stale:false, final:true };
  const inspection = { ...valid.inspection, audio_quality: [stream, {...stream, stream_epoch:"b", expected:0, missing:0}] };
  const quality = parseAdminCallDetails({...valid, inspection}).snapshot.audioQuality;
  expect(quality?.legs).toHaveLength(2);
  expect(quality?.legs[0]?.inbound).toMatchObject({packetLossPercent:1.67, observation:"Local", coverageMs:1200});
  expect(quality?.legs[1]?.inbound?.packetLossPercent).toBeNull();
});

test("keeps local outbound playback separate from remote reception on the same stream", () => {
  const valid = adminCallDetailsResponse();
  const stream = { leg_id:"leg", stream_epoch:"a", participant_id:"caller", transport:"sip",
    direction:"outbound", codec:"pcmu", observation:"local", duration_ms:1200,
    expected:null, missing:null, jitter_ms:null, peak_jitter_ms:null, underruns:1, missing_audio_ms:60,
    buffer:"playout", partial:false, stale:false, final:true };
  const inspection = { ...valid.inspection, audio_quality: [stream, {...stream, observation:"remote",
    buffer:null, underruns:null, missing_audio_ms:null, jitter_ms:3}] };
  const quality = parseAdminCallDetails({...valid, inspection}).snapshot.audioQuality;
  expect(quality?.legs.map(leg => leg.outbound)).toMatchObject([
    {observation:"Local", underruns:1}, {observation:"Remote", jitterMs:3},
  ]);
  expect(quality?.legs[0]?.label).toBe(quality?.legs[1]?.label);
});

test("compares receiver reports on one leg while keeping source epochs separate", () => {
  const valid = adminCallDetailsResponse();
  const stream = { leg_id:"leg", stream_epoch:"a", participant_id:"caller", transport:"sip",
    direction:"inbound", codec:"pcmu", observation:"local", duration_ms:1200,
    expected:60, missing:1, jitter_ms:2, peak_jitter_ms:3, underruns:null, missing_audio_ms:null,
    buffer:null, partial:false, stale:false, final:true };
  const inspection = { ...valid.inspection, audio_quality: [stream, {...stream, direction:"outbound",observation:"remote",stream_epoch:"b",jitter_ms:5}] };
  const quality = parseAdminCallDetails({...valid, inspection}).snapshot.audioQuality;
  expect(quality?.legs).toHaveLength(1);
  expect(quality?.legs[0]?.outbound?.jitterMs).toBe(5);
  expect(quality?.legs[0]?.inbound?.jitterMs).toBe(2);
  inspection.audio_quality.push({...stream,stream_epoch:"c"});
  expect(parseAdminCallDetails({...valid, inspection}).snapshot.audioQuality?.legs).toHaveLength(3);
});
