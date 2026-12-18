import { useEffect, useMemo } from "react";
import { createLatencyFixture, type LatencyFixtureMode } from "./latencyFixtures.js";
import { CallConsole } from "../src/index.js";
import {
  createFixtureController,
  type ExampleScenario,
  type Scenario,
} from "./fixtureClient.js";

export interface WorkbenchProps {
  scenario?: Scenario;
  theme?: "light" | "dark";
  startScenario?: ExampleScenario;
  initialTab?: "chat" | "variables" | "metrics" | "participants";
  animateSpeech?: boolean;
  attached?: boolean;
  latency?: LatencyFixtureMode;
}

export function Workbench({
  scenario = "conversation",
  theme = "dark",
  startScenario = "conversation",
  initialTab = "chat",
  animateSpeech = false,
  attached = true,
  latency,
}: WorkbenchProps) {
  const client = useMemo(
    () => createFixtureController(scenario, startScenario),
    [scenario, startScenario],
  );
  const controller = useMemo(
    () =>
      attached
        ? client
        : {
            details: client.details,
          },
    [attached, client],
  );
  const inspectionController = useMemo(
    () => latency ? { ...controller, latency: createLatencyFixture(latency, "support") } : controller,
    [controller, latency],
  );
  useEffect(() => {
    if (!animateSpeech) return;
    const timer = window.setInterval(() => client.advanceSpeech(), 650);
    return () => window.clearInterval(timer);
  }, [animateSpeech, client]);
  return (
    <CallConsole
      controller={inspectionController}
      initialTab={initialTab}
      maxHeight="100dvh"
      theme={theme}
    />
  );
}
