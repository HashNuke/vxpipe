import type { FlowPublication } from "../flowPublication";
import { agent } from "./edits";
import { pageSnapshot } from "./page-fixtures";
import { stringifySourceJson } from "./source-json";
import type { ExecuteEditorRequest } from "./use-editor";

export type PublicationState = "published" | "unpublished" | "draft" | "unsaved";

// The store compares decoded sources. Preserve array order and lossless integers.
function sortedKeys(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(sortedKeys);
  if (!value || typeof value !== "object") return value;
  const record = value as Record<string, unknown>;
  return Object.fromEntries(Object.keys(record).sort().map(key => [key, sortedKeys(record[key])]));
}

export function publicationFixture(state: PublicationState) {
  const { document } = pageSnapshot("default");
  const intake = agent(document.flowDefinition, "intake");
  intake.prompt = "Welcome the caller and help them schedule a new patient appointment. Ask for their preferred date, time and contact details.";
  let published = state === "draft" ? undefined : stringifySourceJson(sortedKeys(document.flowDefinition));
  if (state === "unpublished") intake.prompt += " Confirm their preferred appointment time before finishing.";
  let publication: FlowPublication = {
    version: published ? 6 : null,
    revision: published ? 9 : null,
    unpublishedChanges: state === "unpublished",
    draftSavedAt: "2026-11-17T11:45:00Z",
    history: published ? [6, 5, 4].map(version => ({
      version, publishedAt: `2026-11-${11 + version}T10:30:00Z`,
    })) : [],
  };
  let saved = {
    document, saved: { flowId: "appointments", revision: 10, publishedRevision: publication.revision, publication },
  };
  const execute: ExecuteEditorRequest = async request => {
    const flowDefinition = stringifySourceJson(sortedKeys(request.flowDefinition));
    const now = new Date().toISOString();
    if (request.action === "save") {
      publication = { ...publication, draftSavedAt: now, unpublishedChanges: !!published && published !== flowDefinition };
      saved = {
        document: { ...document, flowDefinition: request.flowDefinition },
        saved: { ...saved.saved, revision: saved.saved.revision + 1, publication },
      };
      return { status: 201, ...saved.saved };
    }
    if (flowDefinition !== published) {
      published = flowDefinition;
      const version = (publication.version ?? 0) + 1;
      publication = {
        ...publication, version, revision: saved.saved.revision, unpublishedChanges: false,
        history: [{ version, publishedAt: now }, ...publication.history].slice(0, 3),
      };
      saved = { ...saved, saved: { ...saved.saved, publishedRevision: publication.revision, publication } };
    }
    return { status: 200, ...saved.saved };
  };
  return { snapshot: saved, execute, onReload: async () => saved };
}
