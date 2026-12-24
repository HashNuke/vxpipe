import { createCallDetailsStore, type CallDetailsSnapshot } from "@vxpipe/core";
import { dataRequestCallFixture } from "./dataRequestCallFixture";
import { createLatencyFixture, type LatencyFixtureMode } from "../../../../../packages/react/stories/latencyFixtures";
import { AdminJourneyStory } from "./AdminJourneyStory";
import { adminStoryRoute } from "./adminStoryRoute";
import { useEffect, useMemo } from "react";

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
  reconnecting,
  latency = false,
  replay = false,
  playbackError = false,
  downloadAvailable = true,
}: {
  scenario: CallDetailsFixtureScenario;
  replay?: boolean;
  playbackError?: boolean;
  downloadAvailable?: boolean;
  latency?: boolean | LatencyFixtureMode;
  theme: "dark" | "light";
  reconnecting?: boolean;
  initialTab?: "chat" | "variables" | "metrics" | "participants";
}) {
  const state = useMemo(() => {
    const value = callDetailsFixture(scenario);
    if (reconnecting && value.status === "ready") {
      const snapshot = value.controller.details.getSnapshot();
      const details = createCallDetailsStore({
        ...snapshot,
        participants: snapshot.participants.map(person => person.value.state === "speaking"
          ? { ...person, value: { ...person.value, state: "listening" } }
          : person),
      });
      return { ...value, controller: { details } };
    }
    return latency && value.status === "ready"
      ? { ...value, controller: { ...value.controller, latency: createLatencyFixture(typeof latency === "string" ? latency : "available") } }
      : value;
  }, [scenario, latency, reconnecting]);
  const sequence = useMemo(() => {
    if (!replay || scenario !== "data-request-live" || state.status !== "ready") return null;
    const final = state.controller.details.getSnapshot();
    const response = dataRequestCallFixture(final, true, false);
    const frame = (count: number): CallDetailsSnapshot => ({
      ...final,
      timeline: final.timeline.slice(0, count),
      variables: count < 4 ? { state: "unavailable", reason: "not-loaded" }
        : count < 6 ? response.variables : final.variables,
    });
    const details = createCallDetailsStore(frame(1));
    return { page: { ...state, controller: { details } }, details, frame, length: final.timeline.length };
  }, [state, replay, scenario]);
  useEffect(() => {
    if (!sequence) return;
    const timers = Array.from({ length: sequence.length - 1 }, (_, index) =>
      window.setTimeout(() => sequence.details.replaceBaseline(sequence.frame(index + 2)), (index + 1) * 2000));
    return () => timers.forEach(timer => window.clearTimeout(timer));
  }, [sequence]);
  if (adminStoryRoute(window.location.hash).page === "call-details") return <AdminJourneyStory theme={theme} />;
  return (
    <CallDetailsPage
      playbackHref={playbackError ? "data:audio/wav;base64,AAAA" : new URL("./stories/sample-conversation.mp3", import.meta.url).href}
      recordingHref={downloadAvailable ? new URL("./stories/sample-recording.mka", import.meta.url).href : null}
      contextHref={(path) => adminStoryHref(path, theme)}
      compactStatus
      reconnecting={reconnecting}
      state={sequence?.page ?? state}
      initialTab={initialTab}
      initialHistoryFilters={scenario === "keypad-actions" ? { events: "Call events", tools: "With details" }
        : scenario.startsWith("data-request") ? { events: "Call events" } : undefined}
      theme={theme}
    />
  );
}
