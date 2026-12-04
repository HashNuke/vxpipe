import { useMemo, useState } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { EditorTheme } from "./EditorTheme";
import { VoiceField } from "./voice-field";
import { fixtureVoiceCatalog } from "../voiceCatalogFixtures";
import "../admin.css";

type Props = { provider: string; model: string; voice: string; capability?: "text_to_speech" | "speech_to_speech"; theme: "dark" | "light"; fail?: boolean; loading?: boolean; freshness?: "stale" | "miss" };
function VoicePickerStory({ provider, model, voice, capability = "text_to_speech", theme, fail, loading, freshness }: Props) {
  const [value, onChange] = useState(voice);
  const client = useMemo(() => fixtureVoiceCatalog({ fail, loading, freshness }), [fail, loading, freshness]);
  return <EditorTheme theme={theme}><main className="min-h-dvh bg-background p-6 text-foreground sm:p-10">
    <div className="mx-auto max-w-md space-y-6">
      <div className="space-y-2"><h1 className="text-lg font-semibold">{capability === "speech_to_speech" ? "Speech to speech" : "Text to speech"}</h1><p className="text-sm text-muted-foreground">{provider} · {model}</p></div>
      <VoiceField languages={provider === "mistral" ? ["fr"] : undefined} key={`${provider}/${model}`} client={client} provider={provider} model={model} capability={capability}
        value={value} onChange={onChange} path={["options", provider === "rime" ? "speaker" : "voice"]} />
      <p className="text-xs text-muted-foreground">UI preview with sample catalog data.</p>
    </div>
  </main></EditorTheme>;
}
const meta = {
  title: "Vxpipe/Console/Call spec editor/components/Voice picker", component: VoicePickerStory, parameters: { layout: "fullscreen" },
  args: { provider: "cartesia", model: "sonic-3.6", voice: "db6b0ed5-d5d3-463d-ae85-518a07d3c2b4", theme: "dark" },
} satisfies Meta<typeof VoicePickerStory>;
export default meta;
type Story = StoryObj<typeof meta>;
export const Soniox: Story = { args: { provider: "soniox", model: "tts-rt-v2", voice: "Adrian" } };
export const FishAudio: Story = { args: {provider: "fish_audio", model: "s2.1-pro", voice: "9a9cf47702da476aa4629e2506d4a857"} };
export const Cartesia: Story = {};
export const ElevenLabs: Story = { args: { provider: "elevenlabs", model: "eleven_flash_v2_5", voice: "JBFqnCBsd6RMkjVDRZzb" } };
export const Google: Story = { args: { provider: "google", model: "gemini-3.1-flash-tts-preview", voice: "Kore" } };
export const NamesOnly: Story = { args: { provider: "openai", model: "gpt-live-1", voice: "marin", capability: "speech_to_speech" } };
export const Deepgram: Story = { args: { provider: "deepgram", model: "flux", voice: "hannah" } };
export const Unselected: Story = { args: { ...Deepgram.args, voice: "" } };
export const Rime: Story = { args: { provider: "rime", model: "coda", voice: "astra" } };
export const UnavailableSavedVoice: Story = { args: { voice: "saved-private-voice" } };
export const CatalogError: Story = { args: { fail: true } };
export const Loading: Story = { args: { loading: true } };
export const Light: Story = { args: { theme: "light" } };

export const GoogleLive: Story = { args: { provider: "google", model: "gemini-3.8-live", voice: "Kore", capability: "speech_to_speech" } };
export const ElevenLabsRealtime: Story = { args: { provider: "elevenlabs", model: "eleven_realtime_v1_mini", voice: "brian", capability: "speech_to_speech" } };

export const Inworld: Story = { args: { provider: "inworld", model: "inworld-tts-2", voice: "saved-private-voice" } };
export const Sarvam: Story = { args: { provider: "sarvam", model: "bulbul:v4-flash", voice: "saved-private-voice" } };
export const AssemblyAI: Story = { args: { provider: "assemblyai", model: "assemblyai-tts-1", voice: "account-Voice" } };

export const Mistral: Story = { args: { provider: "mistral", model: "voxtral-mini-tts-3-0", voice: "voice_447" } };
export const MistralCatalogError: Story = { args: { ...Mistral.args, fail: true } };
export const MistralLoading: Story = { args: { ...Mistral.args, loading: true } };
export const MiniMax: Story = { args: { provider: "minimax", model: "speech-2.8-turbo", voice: "English_expressive_narrator" } };
export const FishAudioLoading: Story = { args: { ...FishAudio.args, loading: true } };
export const FishAudioError: Story = { args: { ...FishAudio.args, fail: true } };

export const StaleCatalog: Story = { args: { ...Rime.args, freshness: "stale" } };
export const CatalogMiss: Story = { args: { ...Rime.args, freshness: "miss" } };
