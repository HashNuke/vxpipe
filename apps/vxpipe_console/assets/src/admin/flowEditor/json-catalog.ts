import { useContext, useLayoutEffect, useRef } from "react";
import type { ModelCatalog } from "../modelCatalog";
import { applyJson } from "./json-edits";
import { ModelCatalogClientContext } from "./model-catalog-context";
import type { FlowSource, SourceDocument } from "./types";

function missingTtsProviders(source: FlowSource, catalog: ModelCatalog): string[] {
  const selections = [
    source.defaults?.capabilities?.text_to_speech,
    ...Object.values(source.participants).map(participant => participant.capabilities?.text_to_speech),
    source.opening_audio?.type === "text" ? source.opening_audio.text_to_speech : undefined,
  ];
  const providers = selections.flatMap(selection => selection?.provider ? [selection.provider] : []);
  return [...new Set(providers)].filter(provider => !Object.hasOwn(catalog.text_to_speech ?? {}, provider));
}

export function useApplyJson(
  document: SourceDocument, catalog: ModelCatalog, onChange: ((next: SourceDocument) => void) | undefined,
  open: boolean, participantKey?: string,
) {
  const client = useContext(ModelCatalogClientContext);
  const generation = useRef(0);
  useLayoutEffect(() => () => { generation.current++; }, [client, document.source, document.readOnly, open, participantKey]);

  return (text: string): void | Promise<void> => {
    if (!onChange) return;
    const next = applyJson(document, text, participantKey, catalog);
    const missing = missingTtsProviders(next.source, catalog);
    if (!client || !missing.length) {
      onChange(next);
      return;
    }
    const request = ++generation.current;
    return Promise.all(missing.map(async provider =>
      [provider, await client.models(provider, "text_to_speech")] as const
    )).then(entries => {
      if (request !== generation.current) throw new Error("The document changed. Reopen its JSON before applying your edits.");
      const text_to_speech = { ...catalog.text_to_speech, ...Object.fromEntries(entries) };
      onChange(applyJson(document, text, participantKey, { ...catalog, text_to_speech }));
    });
  };
}
