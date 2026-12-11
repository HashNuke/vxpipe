import { useContext, useEffect, useRef, useState } from "react";
import { CredentialNamesContext } from "./credential-names";
import { ModelCatalogClientContext } from "./model-catalog-context";
import type { ModelCatalog } from "../modelCatalog";
import { CapabilityFields } from "./capability-fields";
import { agentModelKinds, type AgentModelMode } from "./agent-models";
import { defaultAgentModelMode, setDefaultAgentModelMode } from "./default-agent-models";
import { firstProviderModels } from "./model-catalog-client";
import { ModelTypeField } from "./model-type-field";
import { DecisionsCallField } from "./decisions-field";
import { setCapability } from "./edits";
import type { InspectorProps } from "./inspectorTypes";

type DefaultModelKind = "speech_to_text" | "text_to_speech" | "speech_to_speech" | "model_inference";
type DefaultsPanelProps = InspectorProps & { catalog: ModelCatalog };

const labels: Record<DefaultModelKind, string> = {
  speech_to_text: "Speech-to-Text (STT)",
  text_to_speech: "Text-to-Speech (TTS)",
  speech_to_speech: "Speech-to-Speech (STS)",
  model_inference: "LLM",
};
export function DefaultsPanel(props: DefaultsPanelProps) {
  const { document, catalog, issues } = props;
  const credentialNames = useContext(CredentialNamesContext);
  const client = useContext(ModelCatalogClientContext);
  const mode = defaultAgentModelMode(document.source);
  const current = useRef(props);
  const credentialsRef = useRef(credentialNames);
  const clientRef = useRef(client);
  const pending = useRef<AbortController | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState(false);
  useEffect(() => { current.current = props; credentialsRef.current = credentialNames; clientRef.current = client; });
  useEffect(() => () => { pending.current?.abort(); }, []);

  async function selectCallMode(next: AgentModelMode) {
    pending.current?.abort();
    const controller = new AbortController();
    pending.current = controller;
    setError(false);
    const latest = () => current.current;
    const activeClient = clientRef.current;
    const missing = agentModelKinds[next].filter((kind) =>
      !latest().document.source.defaults?.capabilities?.[kind] &&
      !Object.values(latest().catalog[kind] ?? {}).some((models) => models.some((model) => model.default)));
    if (latest().document.readOnly) return;
    if (!missing.length || !activeClient) {
      if (!controller.signal.aborted) {
        latest().onChange(setDefaultAgentModelMode(latest().document, next, latest().catalog, credentialsRef.current));
        setLoading(false);
      }
      return;
    }
    // Switch the type immediately so the draft stays editable, then fill the
    // missing recommendation. A failed or empty response keeps the selected
    // type with an editable draft issue.
    latest().onChange(setDefaultAgentModelMode(latest().document, next, latest().catalog, credentialsRef.current));
    setLoading(true);
    try {
      const updates = await Promise.all(missing.map(async (kind) =>
        [kind, await firstProviderModels(activeClient, kind, (models) => models.some((model) => model.default), controller.signal)] as const));
      if (controller.signal.aborted || latest().document.readOnly) return;
      if (defaultAgentModelMode(latest().document.source) !== next) return;
      const merged = { ...latest().catalog, ...Object.fromEntries(updates) } as ModelCatalog;
      latest().onChange(setDefaultAgentModelMode(latest().document, next, merged, credentialsRef.current));
    } catch {
      if (controller.signal.aborted) return;
      setError(true);
    } finally {
      if (!controller.signal.aborted) setLoading(false);
    }
  }

  return <div className="space-y-6">
    <p className="text-xs text-muted-foreground">Participants inherit these models unless they choose their own provider and model.</p>
    <div className="space-y-6 rounded-md border p-4">
      <ModelTypeField label="AI agent type" path={["defaults", "model_type"]} issues={issues} disabled={document.readOnly} value={mode}
        onSelect={(next) => { void selectCallMode(next); }} />
      {loading && <p role="status" className="text-xs text-muted-foreground">Loading models…</p>}
      {error && <p role="alert" className="text-xs text-destructive">No recommended model is available. Select the model type again or <button type="button" className="underline underline-offset-4" onClick={() => { void selectCallMode(mode); }}>retry loading models</button>.</p>}
      <DefaultCapability {...props} kind="text_to_speech" />
      <DefaultCapability {...props} kind="model_inference" />
      <DefaultCapability {...props} kind="speech_to_speech" />
      <DefaultCapability {...props} kind="speech_to_text" />
      <DecisionsCallField {...props} catalog={catalog} />
    </div>
  </div>;
}

function DefaultCapability({ document, onChange, issues, catalog, kind }: DefaultsPanelProps & { kind: DefaultModelKind }) {
  return <section aria-label={labels[kind]} className="space-y-3">
    <h4 className="text-sm font-medium">{labels[kind]}</h4>
    {kind === "speech_to_text" && <p className="text-xs text-muted-foreground">Recognizes caller and staff speech. Media settings control who receives live transcripts and whether transcripts are saved.</p>}
    <CapabilityFields conversationLanguages={document.source.conversation_languages} kind={kind} path={["defaults", "capabilities", kind]} value={document.source.defaults?.capabilities?.[kind]}
      onChange={(selection) => onChange(setCapability(document, null, kind, selection))} catalog={catalog}
      issues={issues} disabled={document.readOnly} defaultLabel={kind === "speech_to_text" ? "Not configured" : "Choose provider"}
      defaultDisabled={kind !== "speech_to_text"} />
  </section>;
}
