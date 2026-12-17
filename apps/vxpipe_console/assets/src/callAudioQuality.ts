import type { CallAudioQuality, CallDetailsSnapshot } from "@vxpipe/core";
import { array, invalid, member, nullableNonnegativeNumber, nullableString, object, revision, string } from "./callInspectionFields";

export function parseAudioQuality(value: unknown, callId: string, participants: CallDetailsSnapshot["participants"]): CallAudioQuality {
  const legs = new Map<string, CallAudioQuality["legs"][number]>();
  const names = new Map(participants.map(p => [p.id, p.value.name]));
  for (const raw of array(value, "audio_quality")) {
    const row = object(raw, "stream");
    const idPart = (key: string) => string(row[key], key);
    const person = idPart("participant_id");
    const id = JSON.stringify([person, idPart("leg_id"), idPart("stream_epoch"), idPart("transport"), idPart("codec")]);
    const direction = member(row.direction, ["inbound", "outbound"], "direction");
    const observation = member(row.observation, ["local", "remote"], "observation");
    const leg = legs.get(id) ?? {
      id,
      label: (names.get(person) ?? "Participant") + " · Leg " + (legs.size + 1),
      codec: idPart("transport").toUpperCase() + " · " + idPart("codec").toUpperCase(),
    };
    if (leg[direction] || typeof row.stale !== "boolean" || typeof row.partial !== "boolean") invalid("stream");
    const expected = row.expected === null ? null : revision(row.expected, "expected");
    const missing = row.missing === null ? null : revision(row.missing, "missing");
    if (expected !== null && missing !== null && missing > expected) invalid("missing");
    const ms = (key: string) => nullableNonnegativeNumber(row[key], key);
    leg[direction] = {
      observation: observation === "local" ? "Local" : "Remote",
      coverageMs: revision(row.duration_ms, "duration_ms"),
      stale: row.stale, partial: row.partial, expected, missing,
      packetLossPercent: expected && missing !== null ? Math.round(missing * 10000 / expected) / 100 : null,
      jitterMs: ms("jitter_ms"), peakJitterMs: ms("peak_jitter_ms"),
      buffer: nullableString(row.buffer, "buffer"),
      underruns: row.underruns === null ? null : revision(row.underruns, "underruns"),
      missingAudioMs: ms("missing_audio_ms"),
    };
    legs.set(id, leg);
  }
  return { callId, legs: [...legs.values()] };
}
