import type { Voice, VoiceCatalogClient, VoiceCatalogDescriptor, VoiceFilters, VoiceScope } from "./voiceCatalog";

// UI-review data, not a live inventory or a provider-availability claim.
// Filter keys/types match the installed catalog adapters; example metadata and demo IDs are illustrative.
const genders = [{ value: "feminine", label: "Feminine" }, { value: "masculine", label: "Masculine" }, { value: "gender_neutral", label: "Gender neutral" }];
type Entry = Voice & { facets: VoiceFilters };
const voice = (id: string, name: string, description: string, facets: VoiceFilters, attributes: string[]): Entry => ({
  id, name, description, facets, attributes: attributes.map((value, index) => ({ key: String(index), label: "Voice property", value })),
});
const cartesia = [
  voice("db6b0ed5-d5d3-463d-ae85-518a07d3c2b4", "Skylar", "A friendly, conversational voice for customer support.", { language: "en", gender: "feminine", is_owner: false }, ["English", "American", "Feminine"]),
  voice("00000000-0000-4000-8000-000000000001", "Rowan", "Measured delivery with a warm, steady tone.", { language: "en", gender: "masculine", is_owner: false }, ["English", "British", "Masculine"]),
  voice("00000000-0000-4000-8000-000000000002", "Anaya", "Bright and clear, with a relaxed conversational pace.", { language: "hi", gender: "feminine", is_owner: false }, ["Hindi", "Feminine"]),
  voice("00000000-0000-4000-8000-000000000003", "Lucía", "Expressive delivery for everyday conversations.", { language: "es", gender: "feminine", is_owner: false }, ["Spanish", "Feminine"]),
  voice("00000000-0000-4000-8000-000000000004", "River", "An even, approachable voice with a light touch.", { language: "en", gender: "gender_neutral", is_owner: true }, ["English", "Gender neutral", "Workspace voice"]),
  voice("00000000-0000-4000-8000-000000000005", "Skylar", "A workspace voice with the same display name.", { language: "en", gender: "feminine", is_owner: true }, ["English", "Feminine", "Workspace voice"]),
];
const elevenlabs = [
  voice("JBFqnCBsd6RMkjVDRZzb", "George", "Warm narration with a composed delivery.", { language: "en", gender: "male", accent: "british", category: "premade", min_notice_period_days: 0 }, ["English", "British", "Male", "Premade"]),
  voice("demo-elevenlabs-maya", "Maya", "An expressive multilingual voice for conversation.", { language: "hi", gender: "female", accent: "indian", category: "professional", min_notice_period_days: 30 }, ["English / Hindi", "Indian", "Female", "Professional"]),
  voice("demo-elevenlabs-alex", "Alex", "A clear, neutral voice for short responses.", { language: "es", gender: "male", accent: "american", category: "generated", min_notice_period_days: 60 }, ["English / Spanish", "American", "Male", "Generated"]),
];
const names = (values: string[]) => values.map(name => ({ id: name, name, attributes: [], facets: {} }));
const descriptors: Record<string, Omit<VoiceCatalogDescriptor, "modelName">> = {
  soniox: { providerName: "Soniox", search: false, filters: [
    { key: "gender", label: "Gender", type: "select", options: ["male", "female", "neutral"].map(value => ({value, label: value})) },
    { key: "age", label: "Age", type: "select", options: ["young", "middle_aged", "old"].map(value => ({value, label: value})) },
    ...["accent", "style", "use_case"].map(key => ({key, label: key, type: "select" as const, options: key === "accent" ? [{value: "british", label: "British"}] : []})),
  ] },
  inworld: { providerName: "Inworld", search: true, preview: true, filters: [{key: "language", label: "Native language", type: "language", options: ["ar", "de", "en", "es", "fr", "he", "hi", "it", "ja", "ko", "nl", "pl", "pt", "ru", "zh"].map(value => ({value, label: value}))}] },
  sarvam: { providerName: "Sarvam", search: true, preview: true, filters: [{key: "style", label: "Use case", type: "select", options: ["ads", "customer", "conversational"].map(value => ({value, label: value.charAt(0).toUpperCase() + value.slice(1)}))}] },
  assemblyai: { providerName: "AssemblyAI", search: true, filters: [{key: "language", label: "Language", type: "select", options: ["English","Spanish"].map(value => ({value, label: value}))}] },

  mistral: { providerName: "Mistral", search: true, filters: [
    { key: "language", label: "Language", type: "language", options: ["en","fr"].map(value => ({value, label: value})) },
    { key: "gender", label: "Gender", type: "select", options: ["female","male","neutral"].map(value => ({value, label: value})) },
  ]},
  minimax: { providerName: "MiniMax", search: true, filters: [
    { key: "type", label: "Voice type", type: "select", options: [{value: "system", label: "System"}, {value: "voice_cloning", label: "Cloned"}, {value: "voice_generation", label: "Generated"}] },
  ]},
  fish_audio: { providerName: "Fish Audio", search: true, filters: [
    { key: "language", label: "Language", type: "language", options: ["en", "zh", "ja", "ko", "es", "fr", "de"].map(value => ({value, label: value})) }, { key: "self", label: "Workspace voices", type: "boolean" },
  ] },
  cartesia: { providerName: "Cartesia", search: true, filters: [
    { key: "language", label: "Language", type: "language", options: ["en", "de", "es", "fr", "hi", "ja", "pt", "zh"].map(value => ({value, label: value})) },
    { key: "gender", label: "Gender", type: "select", options: genders },
    { key: "is_owner", label: "My voices only", type: "boolean" },
  ] },
  elevenlabs: { providerName: "ElevenLabs", search: true, filters: [
    { key: "gender", label: "Gender", type: "select", options: ["male", "female", "neutral"].map(value => ({ value, label: value.charAt(0).toUpperCase() + value.slice(1) })) },
    { key: "language", label: "Language", type: "language", options: ["en", "es", "hi", "fr", "de", "ja"].map(value => ({value, label: value})) },
    { key: "accent", label: "Accent", type: "select", options: ["american","british","indian"].map(value => ({value, label: value})) },
  ] },
  zenmux: { providerName: "ZenMux", search: true, filters: [] },
  google: { providerName: "Google", search: true, filters: [] },
  openai: { providerName: "OpenAI", search: true, filters: [] },
  deepgram: { providerName: "Deepgram", search: true, filters: [] },
  rime: { providerName: "Rime", search: true, filters: [
    { key: "gender", label: "Gender", type: "select", options: [{ value: "Female", label: "Female" }, { value: "Male", label: "Male" }] },
    { key: "country", label: "Country", type: "select", options: [{value: "US", label: "US"}] },
  ] },
};
const entries: Record<string, Entry[]> = {
  morse_code_api: [voice("morse", "Morse 700 Hz", "", {}, [])],
  fixture: [voice("a", "Alpha", "", {}, []), voice("b", "Beta", "", {}, [])],
  soniox: [voice("Adrian", "Adrian", "Clear delivery.", {gender: "male"}, ["Male"]), voice("Maya", "Maya", "Measured delivery.", {accent: "british"}, ["British"])],
  inworld: [{id: "Ashley", name: "Ashley", description: "Sample voice", facets: {language: "en"}, attributes: [{key: "language", label: "Native language", value: "en-US"}]}],
  sarvam: [voice("simran_en_customer", "Simran", "customer", {style: "customer"}, []), voice("shubh_enhi_ads", "Shubh", "ads", {style: "ads"}, [])],
  assemblyai: [voice("aai-kyla", "Kyla", "", {language: "English"}, ["English"]), voice("aai-antonioluis", "Antonio Luis", "", {language: "Spanish"}, ["Spanish"])],

  mistral: [
    {id: "voice_447", name: "Margaret", facets: {language: "en", gender: "female"}, attributes: [{key: "language", label: "Language", value: "en-US"}]},
    {id: "voice_592", name: "Marie", facets: {language: "fr", gender: "female"}, attributes: [{key: "language", label: "Language", value: "fr"}]},
  ],
  minimax: [{id: "English_expressive_narrator", name: "Expressive narrator", description: "", facets: {type: "system"}, attributes: [{key: "type", label: "Voice type", value: "system"}]},
    {id: "Example (Cloned)", name: "Example (Cloned)", description: "", facets: {type: "voice_cloning"}, attributes: [{key: "type", label: "Voice type", value: "voice_cloning"}]}],
  cartesia, elevenlabs,
  fish_audio: [
    voice("9a9cf47702da476aa4629e2506d4a857", "Public example", "", {language: "en", self: false}, ["English"]),
    voice("00000000000000000000000000000001", "Workspace example", "", {language: "es", self: true}, ["Spanish"]),
  ],
  zenmux: names(["Kore", "Puck", "Aoede"]),
  google: [voice("Kore", "Kore", "Firm", {}, []), voice("Puck", "Puck", "Upbeat", {}, []), voice("Aoede", "Aoede", "Breezy", {}, [])],
  openai: names(["marin", "cedar", "alloy", "ash"]),
  deepgram: [voice("hannah", "Hannah", "Clear and thoughtful.", { accent: "american" }, ["American", "Female", "Young"]), voice("kit", "Kit", "Friendly and energetic.", { accent: "british" }, ["British", "Male", "Young adult"]), voice("haley", "Haley", "", {}, [])],
  rime: [voice("astra", "Astra", "Bright and expressive.", { gender: "Female", age: "Young Adult", country: "US" }, ["Female", "Young adult"]), voice("cupola", "Cupola", "Confident, with a warm delivery.", { gender: "Male", age: "Middle Aged", country: "US" }, ["Male", "Middle aged"])],
};
const publicVoice = (item: Entry): Voice => ({ id: item.id, name: item.name, description: item.description, attributes: item.attributes });
function matches(item: Entry, filters: VoiceFilters) {
  return Object.entries(filters).every(([key, value]) => {
    const actual = item.facets[key];
    if (typeof value === "number") return typeof actual === "number" && actual >= value;
    if (Array.isArray(value)) return value.some(entry => Array.isArray(actual) ? actual.includes(entry) : actual === entry);
    return typeof value === "string" && typeof actual === "string" ? actual.toLowerCase() === value.toLowerCase() : actual === value;
  });
}
const modelName = (scope: VoiceScope) => ({ "google/gemini-3.1-flash-tts-preview": "Gemini 3.1 Flash TTS Preview", "sonic-3.6": "Sonic 3.6", eleven_flash_v2_5: "Eleven Flash v2.5", flux: "Flux", "gemini-3.1-flash-tts-preview": "Gemini 3.1 Flash TTS", coda: "Coda", "gpt-live-1": "GPT-Live 1", "gemini-3.8-live": "Gemini 3.8 Live", eleven_realtime_v1_mini: "Eleven Realtime Mini", eleven_realtime_v1_max: "Eleven Realtime Max" })[scope.model] ?? scope.model;
export function fixtureVoiceCatalog({ fail = false, loading = false, freshness }: { fail?: boolean; loading?: boolean; freshness?: "stale" | "miss" } = {}): VoiceCatalogClient {
  return {
    refresh: async () => "queued",
    previewUrl: () => "/unavailable-fixture-preview.mp3",
    describe: async scope => ({ cached: ["rime","elevenlabs","inworld","mistral","minimax","soniox"].includes(scope.provider), freshness, ...(descriptors[scope.provider] ?? { providerName: scope.provider, search: true, filters: [] }), modelName: modelName(scope) }),
    get: async (scope, id) => { if (scope.provider === "elevenlabs" && scope.capability === "speech_to_speech" && id === "brian") return { id, name: "Brian", attributes: [] }; const item = entries[scope.provider]?.find(voice => voice.id === id); return item ? publicVoice(item) : null; },
    list: async (scope, query, signal) => {
      if (loading) await new Promise<never>((_resolve, reject) => { if (signal.aborted) reject(new DOMException("Aborted", "AbortError")); else signal.addEventListener("abort", () => reject(new DOMException("Aborted", "AbortError")), { once: true }); });
      if (fail) throw new Error("Fixture catalog unavailable");
      const search = query.search.toLowerCase().trim();
      const matched = (entries[scope.provider] ?? []).filter(item => matches(item, query.filters) && [item.id, item.name, item.description ?? "", ...item.attributes.map(a => a.value)].join(" ").toLowerCase().includes(search));
      const start = Number(query.cursor ?? 0), end = start + 4;
      return { voices: matched.slice(start, end).map(publicVoice), nextCursor: end < matched.length ? String(end) : null, total: matched.length };
    },
  };
}
export const storyVoiceCatalog = fixtureVoiceCatalog();
