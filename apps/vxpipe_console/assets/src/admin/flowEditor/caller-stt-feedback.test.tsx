import { useState } from "react";
import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { DefaultsPanel } from "./defaults-panel";
import { MediaPolicyFields } from "./media-policy-fields";
import { ParticipantCapabilities } from "./participant-capabilities";
import { editorFixture } from "./editorFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { validateSource } from "./validation";
import type { SourceDocument } from "./types";

afterEach(cleanup);

function DefaultsHarness({ initial = editorFixture }: { initial?: SourceDocument }) {
  const [document, onChange] = useState(initial);
  return <><DefaultsPanel document={document} onChange={onChange} catalog={modelCatalogFixture} /><output data-testid="source">{JSON.stringify(document.flowDefinition)}</output></>;
}

function MediaHarness({ initial = editorFixture }: { initial?: SourceDocument }) {
  const [document, onChange] = useState(initial);
  const props = { document, onChange, issues: validateSource(document.flowDefinition) };
  return <><MediaPolicyFields {...props} participantKey={null} /><output data-testid="source">{JSON.stringify(document.flowDefinition)}</output></>;
}

function HumanSttHarness({ initial = editorFixture }: { initial?: SourceDocument }) {
  const [document, onChange] = useState(initial);
  const props = { document, onChange, issues: validateSource(document.flowDefinition), catalog: modelCatalogFixture };
  return <><ParticipantCapabilities {...props} participantKey="specialist" /><output data-testid="source">{JSON.stringify(document.flowDefinition)}</output></>;
}

test("call STT help keeps recognition separate from saving and live delivery", () => {
  render(<DefaultsHarness />);
  expect(screen.getByText(/Recognizes caller and staff speech/i)).toBeVisible();
  expect(screen.getByText(/Media settings control who receives live transcripts/i)).toBeVisible();
  expect(screen.getByText(/whether transcripts are saved/i)).toBeVisible();
});

test("save transcripts help says denying still recognizes and delivers live", () => {
  render(<MediaHarness />);
  expect(screen.getByText(/Controls transcript storage/i)).toBeVisible();
  expect(screen.getByText(/Speech recognition and live transcript routes have separate settings/i)).toBeVisible();
});

test("human STT help names inherit override and separate saving", () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.defaults = {
    model_type: "llm",
    capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "deepgram", model: "flux-general-multi" },
    },
  };
  render(<HumanSttHarness initial={initial} />);
  expect(screen.getByText(/Inherit uses the call recognizer/i)).toBeVisible();
  expect(screen.getByText(/Media settings control transcript storage and delivery/i)).toBeVisible();
});
