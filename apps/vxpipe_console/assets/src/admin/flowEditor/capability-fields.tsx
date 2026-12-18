import { capabilityProviderName } from "../setupCatalog";
import { CredentialNamesContext } from "./credential-names";
import type { CatalogCapability, ModelCatalog, ModelDescriptor, ModelLanguages } from "../modelCatalog";
import { useContext, useEffect, useRef, useState } from "react";
import { VoiceCatalogContext } from "../voiceCatalog";
import { VoiceField } from "./voice-field";
import { Button } from "../components/ui/button";
import { Skeleton } from "../components/ui/skeleton";
import { ModelField } from "./model-field";
import { ChoiceField } from "./editor-fields";
import { recommendedSelection, selectionForModel } from "./seed";
import type { ModelCatalogClient } from "./model-catalog-client";
import { ModelCatalogClientContext } from "./model-catalog-context";
import type { CapabilitySelection, SourceIssue } from "./types";

type Props = {
  kind: CatalogCapability;
  path: string[];
  value?: CapabilitySelection;
  onChange: (value: CapabilitySelection | undefined) => void;
  catalog: ModelCatalog;
  modelClient?: ModelCatalogClient;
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
export function CapabilityFields(props: Props) {
  return <CapabilityEditor key={JSON.stringify([props.kind, ...props.path])} {...props} />;
}

function CapabilityEditor({ kind, path, value, onChange, catalog, modelClient: modelClientProp, disabled, issues, defaultLabel = "Not configured", defaultDisabled = false, inherited, conversationLanguages }: Props) {
  const credentialNames = useContext(CredentialNamesContext);
  const voiceCatalog = useContext(VoiceCatalogContext);
  const contextClient = useContext(ModelCatalogClientContext);
  const modelClient = modelClientProp ?? contextClient;
  const staticProviders = catalog[kind];
  const [fetchedProviderIds, setFetchedProviderIds] = useState<string[] | null>(null);
  const [fetchedModels, setFetchedModels] = useState<Record<string, ModelDescriptor[]>>({});
  const [pendingProvider, setPendingProvider] = useState<string | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [failedProvider, setFailedProvider] = useState<string | null>(null);
  const [retryNonce, setRetryNonce] = useState(0);
  const requestRef = useRef(0);
  useEffect(() => () => { requestRef.current++; }, []);
  const valueRef = useRef(value);
  const catalogRef = useRef(catalog);
  const credentialRef = useRef(credentialNames);
  const onChangeRef = useRef(onChange);
  useEffect(() => { valueRef.current = value; });
  useEffect(() => { catalogRef.current = catalog; });
  useEffect(() => { credentialRef.current = credentialNames; });
  useEffect(() => { onChangeRef.current = onChange; });
  const loadErrorText = "Model providers are unavailable. Retry to load the available models.";
  useEffect(() => {
    if (!modelClient || fetchedProviderIds !== null) return;
    const controller = new AbortController();
    let cancelled = false;
    void modelClient.providers(kind, controller.signal).then((providers) => {
      if (!cancelled) {
        setFetchedProviderIds(providers.map((provider) => provider.id));
        setLoadError(null);
      }
    }).catch(() => { if (!cancelled && !controller.signal.aborted) setLoadError(loadErrorText); });
    return () => { cancelled = true; controller.abort(); };
  }, [kind, modelClient, staticProviders, fetchedProviderIds, retryNonce]);
  const modelsFor = (provider: string | undefined): ModelDescriptor[] | undefined => {
    if (!provider) return;
    if (staticProviders && Object.hasOwn(staticProviders, provider)) return staticProviders[provider];
    return Object.hasOwn(fetchedModels, provider) ? fetchedModels[provider] : undefined;
  };
  const hasUsableModels = (provider: string | undefined): boolean => {
    const known = modelsFor(provider);
    return !!known && known.length > 0;
  };
  useEffect(() => {
    const provider = value?.provider;
    if (!provider || pendingProvider || !modelClient || !fetchedProviderIds?.includes(provider) || hasUsableModels(provider)) return;
    const controller = new AbortController();
    let cancelled = false;
    void modelClient.models(provider, kind, controller.signal).then((models) => {
      if (cancelled || controller.signal.aborted) return;
      if (!models.length) {
        setFailedProvider(provider);
        setLoadError(loadErrorText);
        return;
      }
      setFetchedModels((prev) => Object.hasOwn(prev, provider) ? prev : { ...prev, [provider]: models });
    }).catch(() => { if (!cancelled && !controller.signal.aborted) { setFailedProvider(provider); setLoadError(loadErrorText); } });
    return () => { cancelled = true; controller.abort(); };
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [kind, modelClient, value?.provider, pendingProvider, staticProviders, fetchedProviderIds, fetchedModels, retryNonce]);
  const selectKnownProvider = (provider: string): boolean => {
    const known = modelsFor(provider);
    if (!known || !known.length) return false;
    requestRef.current++;
    setPendingProvider(null);
    try {
      const merged = { ...catalogRef.current, [kind]: { ...catalogRef.current[kind], [provider]: known } } as ModelCatalog;
      const selected = recommendedSelection(merged, kind, provider, credentialRef.current);
      const latest = valueRef.current;
      const withVad = selected && kind === "speech_to_text" && typeof latest?.vad === "boolean"
        ? { ...selected, vad: latest.vad } : selected;
      setFailedProvider(null);
      setLoadError(null);
      onChangeRef.current(withVad);
      return true;
    } catch {
      setFailedProvider(provider);
      setLoadError(loadErrorText);
      return true;
    }
  };
  const selectAsyncProvider = (provider: string) => {
    if (!modelClient) return;
    const request = ++requestRef.current;
    setPendingProvider(provider);
    setFailedProvider(null);
    setLoadError(null);
    void modelClient.models(provider, kind).then((models) => {
      if (!models.length) throw new Error("empty catalog");
      setFetchedModels((prev) => Object.hasOwn(prev, provider) ? prev : { ...prev, [provider]: models });
      if (requestRef.current !== request) return;
      const merged = { ...catalogRef.current, [kind]: { ...catalogRef.current[kind], [provider]: models } } as ModelCatalog;
      let selected;
      try {
        selected = recommendedSelection(merged, kind, provider, credentialRef.current);
      } catch {
        throw new Error("empty catalog");
      }
      const latest = valueRef.current;
      const withVad = selected && kind === "speech_to_text" && typeof latest?.vad === "boolean"
        ? { ...selected, vad: latest.vad } : selected;
      if (requestRef.current !== request) return;
      setPendingProvider(null);
      setFailedProvider(null);
      onChangeRef.current(withVad);
    }).catch(() => {
      if (requestRef.current !== request) return;
      setPendingProvider(null);
      setFailedProvider(provider);
      setLoadError(loadErrorText);
    });
  };
  const retryLoad = () => {
    const target = failedProvider ?? pendingProvider ?? value?.provider ?? null;
    setLoadError(null);
    if (target && modelClient && !hasUsableModels(target)) {
      if (target === valueRef.current?.provider && pendingProvider == null) {
        setFailedProvider(null);
        setRetryNonce((nonce) => nonce + 1);
        return;
      }
      setFailedProvider(null);
      selectAsyncProvider(target);
      return;
    }
    setFailedProvider(null);
    setRetryNonce((nonce) => nonce + 1);
  };
  const baseIds = staticProviders ? [...Object.keys(staticProviders), ...(fetchedProviderIds ?? []).filter((id) => !Object.hasOwn(staticProviders, id))] : [...(fetchedProviderIds ?? [])];
  for (const extra of [value?.provider, pendingProvider, failedProvider]) {
    if (extra && !baseIds.includes(extra)) baseIds.push(extra);
  }
  const providerIds: string[] | null = staticProviders || fetchedProviderIds !== null || baseIds.length ? baseIds : null;
  const providers = Object.fromEntries((providerIds ?? []).map(id => [id, modelsFor(id)]));
  const providerChoices = (providerIds ?? []).filter(provider => (providers[provider]?.length ?? 0) > 0 || fetchedProviderIds?.includes(provider) || provider === value?.provider || provider === pendingProvider || provider === failedProvider).sort().map(provider => {
    const savedOnly = provider === value?.provider && !(staticProviders && Object.hasOwn(staticProviders, provider)) && !fetchedProviderIds?.includes(provider);
    return {value: provider, label: capabilityProviderName(provider) + (savedOnly ? " (saved)" : "")};
  });
  const activeProvider = pendingProvider ?? value?.provider;
  const activeModels = modelsFor(activeProvider) ?? [];
  const hasActiveModels = hasUsableModels(activeProvider);
  const modelsLoading = !!modelClient && !!activeProvider && !hasActiveModels && !loadError &&
    (fetchedProviderIds === null || fetchedProviderIds.includes(activeProvider));
  const models = activeProvider && Object.hasOwn(providers, activeProvider) ? activeModels : [];
  const model = models.find((model) => model.id === (pendingProvider ? undefined : value?.model));
  const summary = languageSummary(model?.languages, conversationLanguages ?? value?.languages ?? [], value?.provider);
  const voices = model?.voices;
  const savedVoice = voices && value?.options?.[voices.parameter];
  const defaultVoice = voices?.type === "free_text" ? voices.default : voices?.values.find(item => item.default)?.id;
  const voice = savedVoice ?? (kind === "text_to_speech" ? undefined : defaultVoice);
  const languages = value?.provider === "sarvam" ? model?.languages : undefined;
  const preferences = conversationLanguages ?? value?.languages ?? [];
  const locale = languages && (preferences.map(tag => languages.values.find(code => code === tag || code === tag + "-IN")).find(Boolean) ?? languages.default);
  function onProvider(provider: string) {
    if (provider === inherited?.provider) { requestRef.current++; setPendingProvider(null); setFailedProvider(null); onChange(undefined); return; }
    if (!provider) { requestRef.current++; setPendingProvider(null); setFailedProvider(null); onChange(undefined); return; }
    if (selectKnownProvider(provider)) return;
    selectAsyncProvider(provider);
  }
  function onModel(id: string) {
    const selected = models.find((model) => model.id === id);
    if (selected && value && id !== value.model) {
      if (kind !== "text_to_speech" && value.provider === inherited?.provider && id === inherited.model) { onChange(undefined); return; }
      const next = { ...value };
      delete next.options;
      delete next.languages;
      onChange({ ...next, ...selectionForModel(value.provider, selected, kind) });
    }
  }
  return <CapabilityFieldsView {...{ path, issues, disabled, models, modelsLoading, summary, locale, loadError, retryLoad, onProvider, onModel }}
    provider={activeProvider ?? ""}
    providerChoices={[...(inherited ? [] : [{ value: "", label: defaultLabel, disabled: defaultDisabled }]), ...providerChoices]}
    model={pendingProvider ? "" : value?.model ?? ""}
    voiceLoading={modelsLoading && (kind === "text_to_speech" || kind === "speech_to_speech")}
    voiceField={value && !pendingProvider && <>
      {voices && (voiceCatalog && (kind === "text_to_speech" || kind === "speech_to_speech")
        ? <VoiceField languages={preferences} filterLanguages={model?.languages?.values} client={voiceCatalog} provider={value.provider} model={value.model} capability={kind} credential_name={value.credential_name} path={[...path, "options", voices.parameter]} issues={issues} disabled={disabled}
          defaultVoice={kind === "speech_to_speech" ? defaultVoice : undefined} value={typeof voice === "string" ? voice : ""} onChange={voice => onChange({ ...value, options: { ...value.options, [voices.parameter]: voice } })} />
        : <UnavailableVoice hasVoice={Boolean(typeof voice === "string" && voice)} />)}
    </>} />;
}

export function CapabilityFieldsView({ path, issues, disabled, provider, providerChoices, model, models,
  modelsLoading, summary, locale, loadError, retryLoad, onProvider, onModel, voiceLoading, voiceField }: {
  path: string[];
  issues?: SourceIssue[];
  disabled?: boolean;
  provider: string;
  providerChoices: { value: string; label: string; disabled?: boolean }[];
  model: string;
  models: ModelDescriptor[];
  modelsLoading: boolean;
  summary?: string | null;
  locale?: string;
  loadError?: string | null;
  retryLoad: () => void;
  onProvider: (provider: string) => void;
  onModel: (id: string) => void;
  voiceLoading: boolean;
  voiceField?: React.ReactNode;
}) {
  return <fieldset disabled={disabled} className="@container grid min-w-0 grid-cols-1 gap-4 [&_[data-field-path]]:space-y-1.5 [&_[data-slot=label]]:text-xs [&_[data-slot=label]]:text-muted-foreground">
    <div className="grid grid-cols-1 items-start gap-3 @sm:grid-cols-2">
      <ChoiceField label="Provider" path={[...path, "provider"]} issues={issues} disabled={disabled}
        value={provider} choices={providerChoices}
        onChange={onProvider} />
      <ModelField path={[...path, "model"]} issues={issues} disabled={disabled || !provider} loading={modelsLoading} value={model} models={models}
        onChange={onModel} />
    </div>
    {loadError && <p role="alert" className="text-xs text-destructive">{loadError} <button type="button" className="underline underline-offset-4" onClick={retryLoad}>Retry loading models</button></p>}
    {voiceLoading &&
      <div role="status" aria-label="Loading voice details" className="space-y-1.5">
        <span className="text-xs text-muted-foreground">Voice</span>
        <Skeleton className="h-11 w-full" />
      </div>}
    {summary && !modelsLoading && <p className="text-xs text-muted-foreground">{summary}</p>}
    {locale && !modelsLoading && <p className="text-xs text-muted-foreground">
      {locale === "automatic" ? "Recognition language: Automatic" : `Speech language: ${new Intl.DisplayNames(["en"], {type: "language"}).of(locale)} (${locale})`}
    </p>}
    {voiceField}
  </fieldset>;
}

function UnavailableVoice({ hasVoice }: { hasVoice: boolean }) {
  const label = hasVoice ? "Voice name unavailable" : "Choose a voice";
  return <Button variant="outline" disabled aria-label={`Voice: ${label}`}>{label}</Button>;
}
