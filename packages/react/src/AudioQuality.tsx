export type AudioQualityDirection = {
  packetLossPercent?: number | null;
  peakJitterMs?: number | null;
  underruns?: number | null;
  missingAudioMs?: number | null;
};

export type CallAudioQuality = {
  callId: string;
  legs: readonly {
    id: string;
    label: string;
    codec?: string;
    inbound?: AudioQualityDirection;
    outbound?: AudioQualityDirection;
  }[];
};

const rows = [
  ["Packet loss", "packetLossPercent", "%"],
  ["Peak jitter", "peakJitterMs", " ms"],
  ["Buffer underruns", "underruns", ""],
  ["Missing audio", "missingAudioMs", " ms"],
] as const;

export function AudioQuality({ quality }: { quality: CallAudioQuality }) {
  return <section className="vx-audio-quality" aria-label="Audio Quality">
    {quality.legs.map(leg => <table key={leg.id}>
      <caption>{leg.label}{leg.codec && <small>{leg.codec}</small>}</caption>
      <thead><tr><th scope="col">Metric</th><th scope="col">To Vxpipe</th><th scope="col">From Vxpipe</th></tr></thead>
      <tbody>{rows.map(([label, key, unit]) => <tr key={key}>
        <th scope="row">{label}</th>
        {(["inbound", "outbound"] as const).map(direction => {
          const value = leg[direction]?.[key];
          return <td key={direction}>{value == null ? <span aria-label="Unavailable">—</span> : value + unit}</td>;
        })}
      </tr>)}</tbody>
    </table>)}
    <p>To Vxpipe shows received audio. From Vxpipe shows audio sent to the other end of the call. A dash means the measurement is unavailable.</p>
  </section>;
}
