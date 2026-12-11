import { expect, test, vi } from "vitest";
import {
  createVoiceSummariesClient,
  defaultsVoiceFieldKey,
  parseVoiceSummaries,
  participantVoiceFieldKey,
  summaryMatchesSelection,
} from "./voice-summaries";

test("field keys stringify the participant and capability", () => {
  expect(participantVoiceFieldKey("assistant", "text_to_speech")).toBe('["assistant","text_to_speech"]');
  expect(defaultsVoiceFieldKey("speech_to_speech")).toBe('["speech_to_speech"]');
  expect(participantVoiceFieldKey("__entry__", "text_to_speech")).toBe('["__entry__","text_to_speech"]');
});

test("parses a summaries response and rejects malformed voices", () => {
  const voice = { id: "river", name: "River", attributes: [{ key: "language", label: "Language", value: "English" }],
    provider: "elevenlabs", credential_name: "office" };
  expect(parseVoiceSummaries({ summaries: { '["assistant","text_to_speech"]': voice } })).toEqual({
    '["assistant","text_to_speech"]': voice,
  });
  for (const body of [{ summaries: null }, { summaries: { key: { id: "", name: "x", attributes: [] } } }, { summaries: { key: { id: "a", name: "x".repeat(300), attributes: [] } } },
    { summaries: { key: { id: "a", name: "b", attributes: [] } } },
    { summaries: { key: { id: "a", name: "b", attributes: [], provider: "elevenlabs" } } }]) {
    expect(() => parseVoiceSummaries(body)).toThrow();
  }
});

test("omitted and null entries resolve as unresolved without affecting other fields", () => {
  const voice = { id: "river", name: "River", attributes: [], provider: "elevenlabs", credential_name: "office" };
  expect(parseVoiceSummaries({ summaries: {} })).toEqual({});
  expect(parseVoiceSummaries({ summaries: {
    '["assistant","text_to_speech"]': null,
    '["assistant","speech_to_speech"]': voice,
  } })).toEqual({
    '["assistant","text_to_speech"]': null,
    '["assistant","speech_to_speech"]': voice,
  });
});

test("identity requires provider, credential and voice", () => {
  const summary = { id: "river", name: "River", attributes: [], provider: "elevenlabs", credential_name: "office" };
  expect(summaryMatchesSelection(summary, { provider: "elevenlabs", credential_name: "office", voiceId: "river" })).toBe(true);
  expect(summaryMatchesSelection(summary, { provider: "elevenlabs", voiceId: "river" })).toBe(false);
  expect(summaryMatchesSelection(summary, { provider: "elevenlabs", credential_name: "office", voiceId: "other" })).toBe(false);
  expect(summaryMatchesSelection(summary, { provider: "rime", credential_name: "office", voiceId: "river" })).toBe(false);
  expect(summaryMatchesSelection(summary, { provider: "elevenlabs", credential_name: "other", voiceId: "river" })).toBe(false);
});

test("a missing credential defaults to default without raw ids", () => {
  const summary = { id: "river", name: "River", attributes: [], provider: "elevenlabs", credential_name: "default" };
  expect(summaryMatchesSelection(summary, { provider: "elevenlabs", voiceId: "river" })).toBe(true);
  expect(summaryMatchesSelection(summary, { provider: "elevenlabs", voiceId: "other" })).toBe(false);
});

test("fetches summaries once per flow revision with a scoped abortable request", async () => {
  const voice = { id: "river", name: "River", attributes: [], provider: "elevenlabs", credential_name: "office" };
  const key = participantVoiceFieldKey("assistant", "text_to_speech");
  const fetch = vi.fn(async () => new Response(JSON.stringify({ summaries: { [key]: voice } })));
  const client = createVoiceSummariesClient("tenant/one", fetch);
  const signal = new AbortController().signal;
  expect(await client.fetchSummaries("flow-1", 2, signal)).toEqual({ [key]: voice });
  const [path, init] = fetch.mock.calls[0] as unknown as [string, RequestInit];
  const url = new URL(path, "https://console.test");
  expect(url.pathname).toBe("/api/tenants/tenant%2Fone/flows/flow-1/voice-summaries");
  expect(url.searchParams.get("revision")).toBe("2");
  expect(init).toMatchObject({ signal, cache: "no-store", credentials: "same-origin" });
});
