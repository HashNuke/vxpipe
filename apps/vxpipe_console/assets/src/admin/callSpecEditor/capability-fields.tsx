import { capabilityProviderName } from "../setupCatalog";
import { CredentialNamesContext } from "./credential-names";
import type { CatalogCapability, ModelCatalog, ModelLanguages } from "../modelCatalog";
import { useContext } from "react";
import { VoiceCatalogContext } from "../voiceCatalog";
import { VoiceField } from "./voice-field";
import { Button } from "../components/ui/button";
import { ModelField } from "./model-field";
import { ChoiceField } from "./editor-fields";
import { recommendedSelection, selectionForModel } from "./seed";
import type { CapabilitySelection, SourceIssue } from "./types";

type Props = {
  kind: CatalogCapability;
  path: string[];
  value?: CapabilitySelection;
  onChange: (value: CapabilitySelection | undefined) => void;
  catalog: ModelCatalog;
  disabled?: boolean;
  issues?: SourceIssue[];
  defaultLabel?: string;
  defaultDisabled?: boolean;
  conversationLanguages?: string[] | null;
  inherited?: CapabilitySelection;
};

const languageNames = new Intl.DisplayNames(["en"], { type: "language" });
const languageList = new Intl.ListFormat("en-GB", { type: "conjunction" });

function languageSummary(descriptor: ModelLanguages | undefined, preferences: string[], provider?: string) {
  if (descriptor?.default === "input_text" && provider) return `${capabilityProviderName(provider)} uses the language of the input text.`;
  if (descriptor?.detected?.length) {
    return "Auto-detects " + languageList.format(descriptor.detected.map(code => languageNames.of(code) ?? code)) + ".";
  }
  if (!descriptor?.max_hints) return null;
  const supported = new Map(descriptor.values.map(code => [code.toLowerCase(), code]));
  const hints = new Set<string>();
  for (const tag of preferences) {
    const key = tag.toLowerCase();
    const code = supported.get(key) ?? supported.get(key.split("-")[0]!);
    if (code) hints.add(code);
    if (hints.size === descriptor.max_hints) break;
  }
  return hints.size ? `Language hints: ${[...hints].join(", ")}` : "Automatic language detection.";
}

/** Public model and voice remain separate; adapters own their wire-format mapping. */
export function CapabilityFields({ kind, path, value, onChange, catalog, disabled, issues, defaultLabel = "Not configured", defaultDisabled = false, inherited, conversationLanguages }: Props) {
  const credentialNames = useContext(CredentialNamesContext);
  const voiceCatalog = useContext(VoiceCatalogContext);
  const providers = catalog[kind] ?? {};
  const providerChoices = Object.keys(providers).filter(provider => providers[provider]!.length > 0 || provider === value?.provider).sort().map(provider => ({ value: provider, label: capabilityProviderName(provider) }));
  if (value && !Object.hasOwn(providers, value.provider)) {
    providerChoices.push({ value: value.provider, label: `${capabilityProviderName(value.provider)} (saved)` });
  }
  const models = value && Object.hasOwn(providers, value.provider) ? providers[value.provider]! : [];
  const model = models.find((model) => model.id === value?.model);
  const summary = languageSummary(model?.languages, conversationLanguages ?? value?.languages ?? [], value?.provider);
  const voices = model?.voices;
  const savedVoice = voices && value?.options?.[voices.parameter];
  const voice = savedVoice ?? (value?.provider === "zenmux" && voices?.type === "free_text" ? voices.default : undefined);
  const languages = value?.provider === "sarvam" ? model?.languages : undefined;
  const preferences = conversationLanguages ?? value?.languages ?? [];
  const locale = languages && (preferences.map(tag => languages.values.find(code => code === tag || code === tag + "-IN")).find(Boolean) ?? languages.default);
  return <fieldset disabled={disabled} className="@container grid min-w-0 grid-cols-1 gap-4 [&_[data-field-path]]:space-y-1.5 [&_[data-slot=label]]:text-xs [&_[data-slot=label]]:text-muted-foreground">
    <div className="grid grid-cols-1 items-start gap-3 @sm:grid-cols-2">
      <ChoiceField label="Provider" path={[...path, "provider"]} issues={issues} disabled={disabled}
        value={value?.provider ?? ""} choices={[...(inherited ? [] : [{ value: "", label: defaultLabel, disabled: defaultDisabled }]), ...providerChoices]}
        onChange={(provider) => {
          if (provider === inherited?.provider) { onChange(undefined); return; }
          const selected = provider ? recommendedSelection(catalog, kind, provider, credentialNames) : undefined;
          onChange(selected && kind === "speech_to_text" && typeof value?.vad === "boolean"
            ? { ...selected, vad: value.vad } : selected);
        }} />
      <ModelField path={[...path, "model"]} issues={issues} disabled={disabled || !value} value={value?.model ?? ""} models={models}
        onChange={(id) => {
          const selected = models.find((model) => model.id === id);
          if (selected && value) {
            if (value.provider === inherited?.provider && id === inherited.model) { onChange(undefined); return; }
            const next = { ...value };
            delete next.options;
            delete next.languages;
            onChange({ ...next, ...selectionForModel(value.provider, selected) });
          }
        }} />
    </div>
    {summary && <p className="text-xs text-muted-foreground">{summary}</p>}
    {locale && <p className="text-xs text-muted-foreground">
      {locale === "automatic" ? "Recognition language: Automatic" : `Speech language: ${new Intl.DisplayNames(["en"], {type: "language"}).of(locale)} (${locale})`}
    </p>}
    {value && <>
      {voices && (voiceCatalog && (kind === "text_to_speech" || kind === "speech_to_speech")
        ? <VoiceField languages={preferences} filterLanguages={model?.languages?.values} client={voiceCatalog} provider={value.provider} model={value.model} capability={kind} credential_name={value.credential_name} path={[...path, "options", voices.parameter]} issues={issues} disabled={disabled}
          value={typeof voice === "string" ? voice : ""} onChange={voice => onChange({ ...value, options: { ...value.options, [voices.parameter]: voice } })} />
        : <Button variant="outline" disabled aria-label={`Voice: ${voice || "Choose voice"}`}>{typeof voice === "string" ? voice : "Choose voice"}</Button>)}
    </>}
  </fieldset>;
}
