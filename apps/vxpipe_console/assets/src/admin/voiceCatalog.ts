import { createContext } from "react";

/** Authoring contract; provider wire formats and credentials stay behind this boundary. */
export type VoiceScope = { provider: string; model: string; credential_name?: string; capability: "text_to_speech" | "speech_to_speech" };
export type Voice = {
  id: string;
  name: string;
  description?: string;
  attributes: { key: string; label: string; value: string }[];
};
type FilterBase = { key: string; label: string };
export type VoiceFilter = FilterBase & (
  | { type: "select" | "multi_select"; options: { value: string; label: string }[] }
  // Language options carry provider codes; the editor shows their English names.
  | { type: "language"; options: { value: string; label: string }[] }
  | { type: "text"; placeholder?: string }
  | { type: "boolean" }
  | { type: "number"; min?: number; max?: number }
);
export type VoiceFilters = Record<string, string | string[] | boolean | number>;
export type VoiceCatalogDescriptor = { providerName: string; modelName: string; search: boolean; cached?: boolean; freshness?: "fresh" | "stale" | "miss" | "live"; preview?: boolean; filters: VoiceFilter[] };
export type VoiceCatalogQuery = { search: string; filters: VoiceFilters; cursor: string | null };
export type VoiceCatalogPage = { voices: Voice[]; nextCursor: string | null; total?: number };
export type VoiceCatalogClient = {
  refresh?: (scope: VoiceScope) => Promise<"fresh" | "queued">;
  previewUrl?: (scope: VoiceScope, id: string) => string;
  describe: (scope: VoiceScope, signal: AbortSignal) => Promise<VoiceCatalogDescriptor>;
  list: (scope: VoiceScope, query: VoiceCatalogQuery, signal: AbortSignal) => Promise<VoiceCatalogPage>;
  get: (scope: VoiceScope, id: string, signal: AbortSignal) => Promise<Voice | null>;
};

// The app supplies a tenant-scoped HTTP client; Storybook supplies fixture catalogs.
export const VoiceCatalogContext = createContext<VoiceCatalogClient | null>(null);
