import { useState } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { EditorTheme } from "./EditorTheme";
import { ModelField } from "./model-field";
import "../admin.css";

function ModelPicker() {
  const [model, selectModel] = useState("retired-model");
  return <EditorTheme theme="dark"><main className="min-h-dvh bg-background p-6 text-foreground">
    <div className="max-w-sm"><ModelField value={model} onChange={selectModel} path={["model"]} models={[
      {id: "flash-latest", name: "Flash", default: false, context_limit: 65536, voices: null},
      {id: "general-latest", name: "General", default: true, context_limit: 131072, voices: null},
    ]} /></div>
  </main></EditorTheme>;
}
const meta = { title: "Vxpipe/Console/Call spec editor/components/Model picker", component: ModelPicker } satisfies Meta<typeof ModelPicker>;
export default meta;
export const SavedModel: StoryObj<typeof meta> = {};

