import type { AudioQualityDirection, CallAudioQuality } from "@vxpipe/core";
export type { AudioQualityDirection, CallAudioQuality } from "@vxpipe/core";

const rows: readonly [string, (data: AudioQualityDirection) => string | number | null | undefined, string][] = [
  ["Observation", d => [d.observation, d.stale && "Stale", d.partial && "Partial", d.final === false && "Provisional"].filter(Boolean).join(" · ") || null, ""],
  ["Coverage", d => d.coverageMs == null ? null : d.coverageMs / 1000, " s"],
  ["Missing packets", d => d.expected && d.missing != null ? d.missing + " of " + d.expected : null, ""],
  ["Packet loss", d => d.packetLossPercent, "%"],
  ["Latest jitter", d => d.jitterMs, " ms"],
  ["Peak jitter", d => d.peakJitterMs, " ms"],
  ["Buffer", d => d.buffer, ""],
  ["Buffer underruns", d => d.underruns, ""],
  ["Missing audio", d => d.missingAudioMs, " ms"],
];

const directions = ["inbound", "outbound"] as const;

export function AudioQuality({ quality }: { quality: CallAudioQuality }) {
  return <section className="vx-audio-quality" aria-label="Audio Quality">
    {quality.legs.map(leg => <table key={leg.id}>
      <caption>{leg.label}{leg.codec && <small>{leg.codec}</small>}</caption>
      <thead><tr><th scope="col">Metric</th><th scope="col">To Vxpipe</th><th scope="col">From Vxpipe</th></tr></thead>
      <tbody>{rows.map(([label, read, unit]) => {
        const values = directions.map(direction => read(leg[direction] ?? {}));
        if (values.every(value => value == null) && !["Packet loss", "Peak jitter", "Buffer underruns", "Missing audio"].includes(label)) return null;
        return <tr key={label}>
          <th scope="row">{label}</th>
          {values.map((value, i) => <td key={directions[i]}>{value == null ? <span aria-label="Unavailable">—</span> : String(value) + unit}</td>)}
        </tr>;
      })}</tbody>
    </table>)}
    <p>To Vxpipe shows received audio. From Vxpipe shows audio sent to the other end. Remote measurements come from receiver reports. A dash means the measurement is unavailable.</p>
  </section>;
}
