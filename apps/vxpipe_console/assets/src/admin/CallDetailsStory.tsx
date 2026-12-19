import { createLatencyFixture, type LatencyFixtureMode } from "../../../../../packages/react/stories/latencyFixtures";
import { AdminJourneyStory } from "./AdminJourneyStory";
import { adminStoryRoute } from "./adminStoryRoute";
import { useMemo } from "react";

import { CallDetailsPage } from "./CallDetailsPage";
import { adminStoryHref } from "./adminStoryHref";
import {
  callDetailsFixture,
  type CallDetailsFixtureScenario,
} from "./callDetailsFixtures";

export function CallDetailsStory({
  scenario,
  theme,
  initialTab = "chat",
  latency = false,
  playbackError = false,
  downloadAvailable = true,
}: {
  scenario: CallDetailsFixtureScenario;
  playbackError?: boolean;
  downloadAvailable?: boolean;
  latency?: boolean | LatencyFixtureMode;
  theme: "dark" | "light";
  initialTab?: "chat" | "variables" | "metrics" | "participants";
}) {
  const state = useMemo(() => {
    const value = callDetailsFixture(scenario);
    return latency && value.status === "ready"
      ? { ...value, controller: { ...value.controller, latency: createLatencyFixture(typeof latency === "string" ? latency : "available") } }
      : value;
  }, [scenario, latency]);
  if (adminStoryRoute(window.location.hash).page === "call-details") return <AdminJourneyStory theme={theme} />;
  return (
    <CallDetailsPage
      playbackHref={playbackError ? "data:audio/wav;base64,AAAA" : new URL("./stories/sample-conversation.mp3", import.meta.url).href}
      recordingHref={downloadAvailable ? new URL("./stories/sample-recording.mka", import.meta.url).href : null}
      contextHref={(path) => adminStoryHref(path, theme)}
      state={state}
      initialTab={initialTab}
      initialHistoryFilters={scenario === "keypad-actions" ? { events: "Call events", tools: "With details" }
        : scenario.startsWith("data-request") ? { events: "Call events" } : undefined}
      theme={theme}
    />
  );
}
