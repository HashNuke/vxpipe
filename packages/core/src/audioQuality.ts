export type AudioQualityDirection = {
  observation?: "Local" | "Remote";
  coverageMs?: number;
  expected?: number | null;
  missing?: number | null;
  final?: boolean;
  stale?: boolean;
  partial?: boolean;
  buffer?: string | null;
  jitterMs?: number | null;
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
