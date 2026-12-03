---
title: Speech-to-speech integration checklist
description: Duplex session admission, conversation state, tools and recovery acceptance.
---

Apply the [shared connection, release and speech checks](ai-model-integration-checklist.md).

## Speech-to-speech

Record supported operations for the exact model and API route used by the
adapter.

- **Register the adapter.** Implement `Speech.STSProvider` with pure
  `models/0` and `configure/1`. Register the `:sts` module in the provider
  manifest and wire saved selections through capability lookup, option
  validation and activation. Pass the pinned prompt, authorized tool
  declarations and credentials privately. Return public settings, native
  input and output PCM formats, readiness and usage identity in the
  descriptor.
  [Provider contract](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/sts_provider.ex),
  [lookup](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/capability_catalog.ex),
  [activation](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech_to_speech_runtime.ex)
- **Models and voices.** Validate the startup model, voice and any language
  or backend model separately. Test the saved picker selection against the
  provider's session configuration. Expose one recommended model and the
  voice option name where applicable. Record whether voices are fixed,
  curated, fetched per account, or supplied by ID, and whether changing
  voice requires a fresh session.
  [Catalog contract](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/speech/model_catalog_test.exs),
  [voice ID round trip](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/provider_voice_catalog_test.exs)
- **Setup and readiness.** Bind the event channel before blocking I/O. Run
  provider startup under the allocation supervisor and honor the startup and
  command deadlines. Admit media only at the declared readiness level
  (`:initialized` or `:provider_acknowledged`). For negotiated sessions,
  validate the promised model, audio formats and turn settings the protocol
  acknowledges. Exercise any signed-session preparation and cleanup on setup
  failure, owner loss and normal close. Verify that revoked credentials
  block new sessions. Keep the allocation across ordinary turns. When
  preparing it in advance, adopt it before delivery. Emit semantic events
  via `Speech.Event.emit/3` and have the consumer acknowledge them before
  acting.
  [Event contract](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/event.ex),
  [adoption](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/session.ex),
  [allocation startup](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/session_tree.ex)
- **Duplex descriptor.** Declare and test `output_shape` (`:turns` or
  `:continuous`), `output_settlement` (`:transcript_end` or
  `:generation_boundary`), `barge_in` (`:room` or `:provider`), `continuity`
  (`:resumption_handle`, `:history_reseed` or `:none`),
  `tool_cancellation?`, `hold` (`:stop` or `:mute`), `input_cutover` (`nil`
  or `:close` with `hold: :stop`), and `history_reconciliation?` (must be
  false for provider-owned barge-in). Implement `set_input_hold/2` for
  `:mute` and `append_history/2` for `:history_reseed`.
  [Descriptor validation](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/descriptor.ex),
  [callback checks](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/session_tree.ex)
- **VAD and response ownership.** Include the selected `turn_control` in
  `turn_control_supported`. External control requires
  `endpointing: :external`. Provider and hybrid control require
  `speech_start?: true`. Both accept `:provider_semantic` or
  `:provider_gap`. Only provider control accepts `:inferred_gap`. Exercise
  each supported mode. External control uses selected human STT boundaries.
  Hybrid control uses provider onset and the human STT end. Local STT VAD
  belongs to the recognizer. Test typed input where supported and explicit
  errors for unsupported operations.
  [Controller validation](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/descriptor.ex),
  [room controller fixtures](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/room_authority/sts_transcript_modes_test.exs)
- **Input admission.** Feed STS only authorized source frames from the bound
  connection and epoch. Exercise its bounded queue independently of human
  STT. `{:error, :busy}` means the chunk was not accepted. Order explicit
  activity behind accepted PCM and reject stale frames and acknowledgements
  on cutover.
  [Ingress fixtures](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/media/sts_ingress_test.exs)
- **Openings and output admission.** Prove fixed or generated openings
  follow their own readiness and completion rules. A fixed opening must
  preserve its text and an opening must not create caller input. Keep
  automatic or unsolicited audio behind room admission, including during
  setup, hold and transfer. Bind each admitted response to an engine-owned
  identity, grant exact playback credit, and keep input and interruption
  responsive while the sink is blocked. With `response_start?: true`,
  implement atomic `submit_input/3` and associate response starts and tool
  calls with the accepted engine context. After policy checks the consumer
  calls `Session.admit_output/2`. Submit one PCM chunk at a time against the
  granted output reference. Emit `:output_completed` after the last matching
  credit.
  [Producer protocol](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/sts_provider.ex),
  [origin and admission fixtures](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/speech/sts_input_context_test.exs)
- **Transcript and playback evidence.** Declare the source for caller and
  agent text (`input_transcript?`, `output_transcript?` for native text)
  independently of response control. Keep provider IDs private and retain
  the original public turn association for delayed finals. Test missing,
  late, revised and out-of-order text, including text that spans continuous
  audio. Configure `output_speech_to_text` exactly when native output text
  is absent. For agent-output STT, check permission and usage and wait for
  ordered final segments and require `input_finished` to confirm
  `finish_input`. Release the output slot after generation, transcript
  settlement and local playout. Check remote audibility separately. Publish
  spoken history using the settled response and playback evidence. On
  interruption publish only text supported by the played duration, such as
  an aligned prefix.
  [Transcript settlement](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/capability/sts_transcript_settlement_test.exs),
  [finite recognition](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/capability/speech_to_speech_output_stt_test.exs)
- **Interruption and duplex.** Test room-owned barge-in and provider-owned
  overlap as applicable. Include short backchannels and sustained overlap.
  Verify provider acknowledgement or local fencing, the played-duration
  cutoff, rejection of stale audio and a clean next turn. Test hold and
  source replacement for audio leaking across permission changes. For a
  source-controlled cutover, reopen only after the fresh epoch is armed.
  [Overlap and played text](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/room_authority/sts_duplex_call_test.exs),
  [source cutover](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/room_authority/sts_source_cutover.ex)
- **Tools and delegation.** Run only authorized tools through the shared
  executor. Record whether the session exposes native calls, uses a
  delegated backend, or has no tool support. Verify call/result identity,
  multiple pending calls, duplicates, denials, cancellation, late results
  and continuation as applicable. Check whether tool work can continue
  while speech proceeds. Keep tool completion and spoken completion
  distinct and prevent replay of side effects on reconnect. Deliver a result
  through `submit_input/3` with current response context for origin-aware
  sessions, or `send_tool_result/3` for context-free sessions that support
  tools.

  Test a pending tool result that arrives during hold, including a transfer
  hold. With `hold: :stop` and `input_cutover: nil`, the capability holds
  input and fences output locally. For external or hybrid turn control, it
  stops with `:unsafe_hold` if input is still active. On an open held
  session, expect `{:error, :held}` and verify delivery after release. With
  `hold: :mute`, the capability calls `Session.set_input_hold/2` with
  `true`. Verify that an authorized result reaches the provider during hold.
  [Tool-result callbacks](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/sts_provider.ex),
  [hold behavior](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/capability/speech_to_speech/hold.ex),
  [result admission](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/capability/speech_to_speech/response_origins.ex)
- **Continuity and usage.** Verify expiry and reconnect through native
  resumption, bounded reseeding from committed history, or explicit loss of
  continuity. When continuity is supported, prove remembered context on an
  actual replacement connection and fence its predecessor. Test ambiguous
  recovery without replaying uncertain input or duplicating history on
  resume. Attribute voice, recognition and delegated model usage separately
  and keep resumption data private.
  [Recognition usage](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/capability/speech_to_speech_output_stt_test.exs),
  [delegated usage](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/openai/gpt_live_usage.ex)
- **Saved-room acceptance.** Run the STS conformance fixtures and a local
  wire fixture for network adapters. Exercise a saved room and run
  hosted-provider checks in the default-excluded live lane. Select STS as
  the agent’s sole response path. Cover an opening, audio in both
  directions, several turns, barge-in, an authorized tool round trip where
  supported, and the declared recovery behavior. Check audibility on the
  supported client or carrier.
  [Conformance](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/speech/sts_conformance_test.exs),
  [hosted fixture](../../../apps/vxpipe_call_engine/test/integration/gpt_live_hosted_test.exs),
  [output credit and settlement](speech-runtime.md#output-credit-and-settlement)

## Provider-specific deviations and reusable handling

Reuse the session profile that matches the provider's turn evidence,
interruption owner, tool lifecycle and continuity. Keep wire events within
the adapter and preserve the room's admission, playback and tool contracts.

| Integration | Difference and Vxpipe handling |
| --- | --- |
| ElevenLabs Realtime | Provider turn evidence, room barge-in and `:transcript_end` text settlement. Named and account voice IDs pass through to setup. On interruption the adapter emits `:tool_cancelled` for pending calls on that response. With `hold: :stop` and `input_cutover: :close`, the capability fences output and stops as `:input_cutover` on hold or an input-origin cutover. Unexpected socket loss stops the provider as `:session_failed` (`continuity: :none`). Realtime maps `response.function_call_arguments.done` to a call and sends a `function_call_output` via `conversation.item.create`. The separate signed-agent protocol uses `client_tool_call` and `client_tool_result` and has a remote-agent lease with checked cleanup. [Profile](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/elevenlabs/realtime_session.ex), [Realtime codec](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/elevenlabs/realtime.ex), [agent codec](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/elevenlabs/agent_protocol.ex) |
| Gemini Live | Select provider detection or disable automatic detection and send explicit activity. Setup sends a prebuilt voice name. The adapter declares `:generation_boundary` text settlement and `hold: :stop`. Calls, results and cancellations carry native call IDs. Resume uses a private handle at an unambiguous, idle, playback-settled checkpoint. [Setup](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/google/sts.ex), [descriptor](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/google/sts_session.ex), [resumption](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/google/sts_resumption.ex) |
| OpenAI GPT-Live | Configure the speech model, voice and delegated Responses model separately. Caller turns are inferred for publication from input transcript timestamps and the duration of caller audio pushed since the last fragment. The provider controls responses and barge-in. Continuous agent PCM is segmented separately for playback. Hold mutes input on the open session via `set_input_hold/2`. The descriptor declares `tool_cancellation?: false`. The adapter tracks host calls and continues a completed tool delegation once all pending results return. On supported reconnect, reseed from published history and carry late results from tracked calls into replacement context. [Session](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/openai/gpt_live_session.ex), [caller inference](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/duplex/turn_inference.ex), [delegation](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/openai/gpt_live_delegation.ex) |
| Morse duplex | Credential-free local reference with the GPT-Live duplex facts. Exercise continuous output, provider-owned overlap, mute hold and scripted history reseed. [Morse session](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/morse_code/duplex_sts_session.ex), [profile](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/provider/morse_code_duplex/profile.ex) |
