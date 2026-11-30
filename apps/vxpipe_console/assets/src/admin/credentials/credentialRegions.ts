import type { ServiceProvider } from "../serviceTypes";

const assemblyAIRegions = [
  { value: "us", label: "United States" },
  { value: "eu", label: "European Union" },
];

export const credentialRegions: Partial<Record<ServiceProvider, readonly { value: string; label: string }[]>> = {
  assemblyai: assemblyAIRegions,
  minimax: [
    { value: "global", label: "International" },
    { value: "cn", label: "Mainland China" },
  ],
  soniox: [
    ...assemblyAIRegions,
    { value: "jp", label: "Japan" },
    { value: "in", label: "India" },
  ],
};
