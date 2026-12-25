import { useState } from "react";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { SourceDocument } from "./types";
import { validateSource } from "./validation";

export function useInspectorFixture(initial: SourceDocument, participant: string, initialTab: string) {
  const [document, onChange] = useState(initial);
  const [selectedNodeId, select] = useState<string | null>(participant);
  const [tab, onTabChange] = useState(initialTab);
  function onRemoved() {
    select(null);
    onTabChange("connection");
  }
  return {
    document, onChange, selectedNodeId, onRenamed: select, onRemoved, tab, onTabChange,
    issues: validateSource(document.flowDefinition), catalog: modelCatalogFixture,
  };
}
