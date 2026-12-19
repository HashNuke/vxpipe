import type { CallAudioQuality, CallDetailsSnapshot } from "@vxpipe/core";
import { array, invalid, member, nullableNonnegativeNumber, nullableString, object, revision, string } from "./callInspectionFields";

export function parseAudioQuality(value: unknown, callId: string, participants: CallDetailsSnapshot["participants"]): CallAudioQuality {
  const legs = new Map<string, CallAudioQuality["legs"][number]>();
  const legNumbers = new Map<string, number>();
  const epochs = new Set<string>();
  const names = new Map(participants.map(p => [p.id, p.value.name]));
  const counts = new Map<string, number>();
  const streams = array(value, "audio_quality").map(raw => {
    const row = object(raw, "stream");
    const idPart = (key: string) => string(row[key], key);
    const person = idPart("participant_id");
    const legKey = JSON.stringify([person, idPart("leg_id")]);
    if (!legNumbers.has(legKey)) legNumbers.set(legKey, legNumbers.size + 1);
    const medium = JSON.stringify([legKey, idPart("transport"), idPart("codec")]);
    const direction = member(row.direction, ["inbound", "outbound"], "direction");
    const observation = member(row.observation, ["local", "remote"], "observation");
    const network = (direction === "inbound") === (observation === "local") && row.buffer === null;
    if (network) counts.set(medium + direction, (counts.get(medium + direction) ?? 0) + 1);
    return {row,idPart,person,legKey,medium,direction,observation,network};
  });
  for (const {row,idPart,person,legKey,medium,direction,observation,network} of streams) {
    const key = JSON.stringify([medium, idPart("stream_epoch"), direction, observation]);
    if (epochs.has(key)) invalid("duplicate stream");
    epochs.add(key);
    // Opposite receivers generate their epoch IDs independently. Only pair
    // unambiguous single epochs. Never merge counts or pair by array position.
    const pair = network && counts.get(medium + "inbound") === 1 && counts.get(medium + "outbound") === 1;
    const id = pair ? medium : key;
    const leg = legs.get(id) ?? {
      id,
      label: (names.get(person) ?? "Unknown speaker") + " · Leg " + legNumbers.get(legKey),
      codec: idPart("transport").toUpperCase() + " · " + idPart("codec").toUpperCase() + " · Stream " + (legs.size + 1),
    };
    if (leg[direction] || typeof row.final !== "boolean" || typeof row.stale !== "boolean" || typeof row.partial !== "boolean") invalid("stream");
    const expected = row.expected === null ? null : revision(row.expected, "expected");
    const missing = row.missing === null ? null : revision(row.missing, "missing");
    if (expected !== null && missing !== null && missing > expected) invalid("missing");
    const ms = (key: string) => nullableNonnegativeNumber(row[key], key);
    leg[direction] = {
      observation: observation === "local" ? "Local" : "Remote",
      coverageMs: revision(row.duration_ms, "duration_ms"),
      final: row.final, stale: row.stale, partial: row.partial, expected, missing,
      packetLossPercent: expected && missing !== null ? Math.round(missing * 10000 / expected) / 100 : null,
      jitterMs: ms("jitter_ms"), peakJitterMs: ms("peak_jitter_ms"),
      buffer: row.buffer === "direct_playout" ? "Direct playback" : nullableString(row.buffer, "buffer"),
      underruns: row.underruns === null ? null : revision(row.underruns, "underruns"),
      missingAudioMs: ms("missing_audio_ms"),
    };
    legs.set(id, leg);
  }
  return { callId, legs: [...legs.values()] };
}
