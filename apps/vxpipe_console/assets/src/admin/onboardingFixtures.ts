import type { OnboardingPageState, OnboardingProvider } from "./onboardingTypes";
import type { ServiceProvider } from "./serviceTypes";

export const onboardingSamples: OnboardingPageState["samples"]["items"] = [
  { id: "voice-conversation", name: "Voice conversation", status: "available" },
  { id: "agent-handoff", name: "Agent handoff", status: "available" },
  { id: "human-handoff", name: "Human handoff", status: "available" },
];

const providerDetails: Record<
  Exclude<ServiceProvider, "vertex_ai">,
  Pick<OnboardingProvider, "label" | "services">
> = {
  morse_code_api: { label: "MorseCode API", services: ["Speech to text", "Text to speech"] },
  soniox: { label: "Soniox", services: ["Speech to text", "Text to speech"] },
  cartesia: { label: "Cartesia", services: ["Speech to text", "Text to speech"] },
  inworld: { label: "Inworld", services: ["Speech to text", "Language models", "Text to speech"] },
  sarvam: { label: "Sarvam", services: ["Speech to text", "Language models", "Text to speech"] },
  assemblyai: { label: "AssemblyAI", services: ["Speech to text", "Text to speech"] },
  minimax: { label: "MiniMax", services: ["Text to speech"] },
  fish_audio: { label: "Fish Audio", services: ["Speech to text", "Text to speech"] },
  elevenlabs: { label: "ElevenLabs", services: ["Speech to text", "Text to speech", "Speech to speech"] },
  deepgram: {
    label: "Deepgram",
    services: ["Speech to text", "Text to speech"],
  },
  google: { label: "Google AI Studio", services: ["Language model"] },
  jev: { label: "TypeSafe", services: ["Decisions"] },
  openai: { label: "OpenAI", services: ["Language model", "Speech to speech"] },
  mistral: { label: "Mistral", services: ["Speech to text", "Language model", "Text to speech"] },
  deepseek: { label: "DeepSeek", services: ["Language model"] },
  openrouter: { label: "OpenRouter", services: ["Language model"] },
  fireworks: { label: "Fireworks AI", services: ["Language model"] },
  zenmux: { label: "ZenMux", services: ["Language model", "Text to speech"] },
  rime: { label: "Rime", services: ["Text to speech"] },
  telnyx: { label: "Telnyx", services: ["Telephony"] },
  twilio: { label: "Twilio", services: ["Telephony"] },
};

export function onboardingProvider(
  provider: Exclude<ServiceProvider, "vertex_ai">,
  status: OnboardingProvider["status"],
  options: Pick<
    OnboardingProvider,
    "lastValidatedAt" | "message" | "source"
  > = {},
): OnboardingProvider {
  return { provider, status, ...providerDetails[provider], ...options };
}

export const readyOnboardingState: OnboardingPageState = {
  tenant: { status: "ready", key: "demo-tenant", name: "Demo" },
  providers: [
    onboardingProvider("deepgram", "valid", {
      lastValidatedAt: "2026-09-18T04:30:00Z",
    }),
    onboardingProvider("google", "valid", {
      lastValidatedAt: "2026-09-18T04:31:00Z",
    }),
  ],
  samples: { status: "ready", items: onboardingSamples },
};
