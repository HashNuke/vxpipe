---
title: Speech-to-speech integration checklist
description: Duplex session admission, conversation state, tools and recovery acceptance.
---

Apply the [shared connection, release and speech checks](ai-model-integration-checklist.md).

## Speech-to-speech

Record supported operations for the exact model and API route used by the
adapter.

- **Models and voices.** Validate the startup model, voice and any language
  or backend model separately. Test the saved picker selection against the
  provider's session configuration. Record whether voices are fixed,
  curated, fetched per account, or supplied by ID, and whether changing
  voice requires a fresh session.

- **Setup and readiness.** Verify the provider's setup acknowledgement,
  negotiated audio formats and voice, and any remote agent or signed session
  setup before admitting media. Bound startup and prove cleanup on setup
  failure, owner loss and normal close. Verify that revoked credentials
  block new sessions.
- **VAD and response ownership.** Declare who detects speech, commits input
  and starts a response. Exercise each supported mode, including provider
  detection, explicit activity with provider VAD disabled, or inferred
  boundaries for continuous audio without turn events. Check audio and typed
  input only where supported, and reject unsupported controls explicitly.
  The STT local VAD setting applies to the separate STT path.
- **Openings and output admission.** Prove fixed or generated openings
  follow their own readiness and completion rules. Keep automatic or
  unsolicited audio behind room admission, including during setup, hold
  and transfer. Bind each admitted response to an engine-owned identity,
  grant exact playback credit, and keep input and interruption responsive
  while the sink is blocked.
- **Transcript and playback evidence.** Declare the source for caller and
  agent text and when each settles. Test missing, late, revised and
  out-of-order text, as well as transcripts that span continuous audio.
  If a separate recognizer receives audio, check permission, finite-input
  drain and usage. Distinguish provider generation, locally settled playback
  and remote audibility. Publish spoken history using the settled response
  and playback evidence so cancelled speech stays out.
- **Interruption and duplex.** Test room-owned barge-in and provider-owned
  overlap as applicable. Include short backchannels and sustained overlap.
  Verify provider acknowledgement or local fencing, the played-duration
  cutoff, rejection of stale audio and a clean next turn. Test hold and
  source replacement for audio leaking across permission changes.
- **Tools and delegation.** Run only authorized tools through the shared
  executor. Record whether the session exposes native calls, uses a
  delegated backend, or has no tool support. Verify call/result identity,
  multiple pending calls, duplicates, denials, cancellation, late results
  and continuation as applicable. Check whether tool work can continue
  while speech proceeds. Keep tool completion and spoken completion
  distinct and prevent replay of side effects on reconnect.
- **Continuity and usage.** Verify expiry and reconnect through native
  resumption, bounded reseeding from committed history, or explicit loss
  of continuity. When continuity is supported, prove remembered context on
  an actual replacement connection and fence its predecessor. Attribute voice,
  recognition and delegated model usage to the right source and keep
  resumption data private.
- **Saved-room acceptance.** Run the STS conformance fixtures and a
  default-excluded hosted call. Cover an opening, audio in both directions,
  several turns, barge-in, an authorized tool round trip where supported,
  and the declared recovery behavior. Check audibility on the supported
  client or carrier.
  [Output credit and settlement](speech-runtime.md#output-credit-and-settlement)

## Provider-specific deviations and reusable handling

Reuse the session profile that matches the provider's turn evidence,
interruption owner, tool lifecycle and continuity. Keep wire events within
the adapter and preserve the room's admission, playback and tool contracts.

| Integration | Difference and Vxpipe handling |
| --- | --- |
| ElevenLabs Realtime | The adapter uses provider turn evidence with room-owned barge-in and exposes named or account voice choices through the shared picker. The signed-agent path leases a remote agent and releases it on teardown. Tool serialization follows the selected transport. [Realtime session](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/elevenlabs/realtime_session.ex), [signed-agent protocol](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/elevenlabs/agent_protocol.ex) |
| Gemini Live | The adapter supports provider turn detection or explicit activity with automatic detection disabled. Setup sends a prebuilt voice name. Native tool calls, results and cancellations are mapped by call ID. Reconnection uses a validated native resumption handle. [Gemini STS adapter](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/google/sts.ex), [session management](https://aistudio.google.com/docs/live-api/session-management) |
| OpenAI GPT-Live | The speech model, voice and delegated Responses backend model are separate. The adapter infers boundaries from continuous streams and the provider controls barge-in. Vxpipe returns pending tool results before continuing the backend and reseeds a fresh session from committed history after a supported reconnect. [GPT-Live session](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/openai/gpt_live_session.ex), [socket fixtures](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/capability/gpt_live_fake_socket_test.exs), [delegation](https://developers.openai.com/api/docs/guides/live-delegation) |
