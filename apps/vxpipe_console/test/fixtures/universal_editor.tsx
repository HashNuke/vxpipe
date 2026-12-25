import React from "react";
import { createRoot } from "react-dom/client";
import { FlowEditor } from "../../assets/src/admin/flowEditor/flow-editor";
import { EditorTheme } from "../../assets/src/admin/flowEditor/EditorTheme";
import { createEditorApi } from "../../assets/src/admin/flowEditor/editor-api";
import { parseSource } from "../../assets/src/admin/flowEditor/source";

const bootstrap = await fetch("/__editor/bootstrap").then(response => response.json());
const api = createEditorApi(bootstrap.tenant, "local-browser-acceptance", fetch);
let savedId: string | undefined;
createRoot(document.getElementById("root")!).render(
  <EditorTheme theme="dark"><FlowEditor
    snapshot={{ document: parseSource(JSON.stringify(bootstrap.flow_definition)) }}
    catalog={bootstrap.catalog} lookups={bootstrap.lookups}
    execute={api.execute} backHref="/" servicesHref="/"
    onNavigate={() => {}}
    onSaved={saved => { savedId = saved.flowId; Object.assign(window, { universalEditorSaved: saved }); }}
    onReload={signal => api.read(savedId!, signal)}
  /></EditorTheme>,
);
