import type { ServiceProvider } from "../serviceTypes";

const assemblyAIRegions = [
  { value: "us", label: "United States" },
  { value: "eu", label: "European Union" },
];

export const credentialRegions: Partial<Record<ServiceProvider, readonly { value: string; label: string }[]>> = {
  assemblyai: assemblyAIRegions,
  soniox: [
    ...assemblyAIRegions,
    { value: "jp", label: "Japan" },
    { value: "in", label: "India" },
  ],
};
