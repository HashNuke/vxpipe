import { useState } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { EditorTheme } from "./EditorTheme";
import { VoiceSummariesProvider } from "./voice-summary-context";
import { participantVoiceFieldKey } from "./voice-summaries";
import { VoiceField } from "./voice-field";
import type { VoiceCatalogClient } from "../voiceCatalog";
import type { EditorFetch } from "./editor-api";
import "../admin.css";

const river = { id: "river", name: "River", attributes: [{ key: "language", label: "Language", value: "English" }],
  provider: "elevenlabs", credential_name: "office" };
const fieldKey = participantVoiceFieldKey("assistant", "text_to_speech");

function catalog(get: VoiceCatalogClient["get"]): VoiceCatalogClient {
  return {
    describe: async () => ({ providerName: "ElevenLabs", modelName: "Flash", search: true, filters: [] }),
    get,
    list: async () => ({ voices: [river], nextCursor: null }),
  };
}

function summariesFetch(summaries: Record<string, unknown> | null): EditorFetch {
  if (summaries === null) return () => new Promise(() => {});
  return async () => new Response(JSON.stringify({ summaries }));
}

function Field({ fetchImpl, get }: { fetchImpl: EditorFetch; get: VoiceCatalogClient["get"] }) {
  const [value, onChange] = useState("river");
  return <EditorTheme theme="dark"><main className="min-h-dvh bg-background p-6 text-foreground">
    <div className="max-w-sm"><VoiceSummariesProvider tenant="demo" opened={{ flowId: "reception", revision: 3 }} fetchImpl={fetchImpl}>
      <VoiceField client={catalog(get)} provider="elevenlabs" model="eleven_flash_v2_5" capability="text_to_speech" credential_name="office"
        path={["participants", "assistant", "capabilities", "text_to_speech", "options", "voice"]} value={value} onChange={onChange} />
    </VoiceSummariesProvider></div>
  </main></EditorTheme>;
}

const meta = { title: "Vxpipe/Console/Flow Editor/components/Voice summaries", component: Field } satisfies Meta<typeof Field>;
export default meta;

/** The summaries request is inflight: every voice field shows a skeleton, never the raw voice id. */
export const LoadingSkeleton: StoryObj<typeof meta> = {
  args: { fetchImpl: summariesFetch(null), get: async () => river },
};

/** The saved summary arrives and is used directly with no per-field lookup. */
export const SummaryLoaded: StoryObj<typeof meta> = {
  args: { fetchImpl: summariesFetch({ [fieldKey]: river }), get: async () => { throw new Error("must not look up a summarized voice"); } },
};

/** An unresolvable saved voice keeps a generic label instead of its raw id. */
export const UnavailableVoice: StoryObj<typeof meta> = {
  args: { fetchImpl: summariesFetch({}), get: async () => null },
};
