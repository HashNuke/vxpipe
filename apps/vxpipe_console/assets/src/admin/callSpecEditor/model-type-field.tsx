import { useContext, useEffect, useRef, useState } from "react";
import type { CatalogCapability, ModelCatalog } from "../modelCatalog";
import { agentModelKinds, type AgentModelMode } from "./agent-models";
import { ChoiceField } from "./editor-fields";
import { firstProviderModels } from "./model-catalog-client";
import { ModelCatalogClientContext } from "./model-catalog-context";
import type { SourceIssue } from "./types";

type Props = {
  value: AgentModelMode | "inherit"; onInherit?: () => void; path: string[]; issues?: SourceIssue[]; disabled?: boolean; hint?: string;
  catalog: ModelCatalog; configured: (kind: CatalogCapability) => boolean;
  onSelect: (mode: AgentModelMode, catalog: ModelCatalog) => void;
};

export function ModelTypeField(props: Props) {
  const client = useContext(ModelCatalogClientContext);
  const current = useRef(props);
  const pending = useRef<AbortController | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState(false);
  useEffect(() => { current.current = props; });
  useEffect(() => () => pending.current?.abort(), []);

  const missing = (mode: AgentModelMode) => agentModelKinds[mode].filter(kind =>
    !props.configured(kind) && !Object.values(props.catalog[kind] ?? {}).some(models => models.some(model => model.default)));
  async function select(mode: AgentModelMode) {
    pending.current?.abort();
    const controller = new AbortController();
    pending.current = controller;
    setError(false);
    const kinds = missing(mode);
    setLoading(kinds.length > 0);
    if (!kinds.length) {
      props.onSelect(mode, props.catalog);
      return;
    }
    try {
      const updates = await Promise.all(kinds.map(async kind =>
        [kind, await firstProviderModels(client!, kind, models => models.some(model => model.default), controller.signal)] as const));
      if (!controller.signal.aborted && !current.current.disabled) {
        current.current.onSelect(mode, {...current.current.catalog, ...Object.fromEntries(updates)});
      }
    } catch {
      if (!controller.signal.aborted) setError(true);
    } finally {
      if (!controller.signal.aborted) setLoading(false);
    }
  }
  function change(next: string) {
    if (next === "inherit") {
      pending.current?.abort();
      setLoading(false);
      setError(false);
      props.onInherit?.();
    } else if (next === "llm" || next === "speech_to_speech") {
      void select(next);
    }
  }

  return <>
    <ChoiceField label="Model type" layout="inline" path={props.path} issues={props.issues} hint={props.hint}
      disabled={props.disabled} value={props.value} choices={[
        ...(props.onInherit ? [{value: "inherit", label: "Inherit from call settings"}] : []),
        {value: "llm", label: "LLM + Text-to-Speech", disabled: !client && missing("llm").length > 0},
        {value: "speech_to_speech", label: "Speech-to-Speech", disabled: !client && missing("speech_to_speech").length > 0},
      ]} onChange={change} />
    {loading && <p role="status" className="text-xs text-muted-foreground">Loading models…</p>}
    {error && <p role="alert" className="text-xs text-destructive">No recommended model is available. Select the model type again to retry.</p>}
  </>;
}
