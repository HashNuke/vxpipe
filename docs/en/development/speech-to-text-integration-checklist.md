---
title: Speech-to-text integration checklist
description: Realtime recognition, turn ownership, language hints and finite-stream settlement.
---

Apply the [shared setup checks](ai-model-integration-checklist.md) and the
[speech adapter checklist](providers-and-integrations.md#speech-adapter-checklist).

- **Qualify realtime input.** Implement `Speech.STTProvider` with pure
  `models/0` and `configure/1`. Match the descriptor's input format to the
  wire codec, sample rate, channels and framing. Trace saved model and
  language selections through validation to the actual request. Test
  automatic detection, supported hints, hint limits and unsupported
  selections for the model in the supported region.
  [Model language policies](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/model_languages.ex)
- **Bound ingress.** `push_audio/2` returns `:ok` when the bounded slot
  accepts the chunk. On `{:error, :busy}` the chunk was never accepted,
  earlier work remains valid, and the caller decides whether to retry.
  Exercise overload and the command deadline. If declaring `frame_input?`,
  implement `push_frame/2` through the same slot and preserve the provider
  bytes.
  [STT callbacks](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/stt_provider.ex)
- **Verify descriptor claims per mode.** Conversational STT requires
  `speech_start?: true` and one of `:provider_semantic`, `:provider_gap`,
  `:local_gap` or `:inferred_gap`. The last requires explicit
  `speech_start_evidence` of `:transcript` or `:local_acoustic`. Match
  `eager_end?` and `resume?` to emitted events. Eager end requires a
  provider semantic or gap endpoint. Match the ready event and usage
  identity to the descriptor. Flux and Gemini declare
  `:provider_acknowledged` and `:provider_reported` provenance. Inworld and
  Soniox declare `:initialized` and `:locally_measured`.
  [Descriptor validation](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/descriptor.ex)
- **Verify both local VAD settings for human STT.** By default the first
  nonempty transcript opens the turn and the recognizer endpoint closes it.
  Cover a final-only turn, interim replacement and late finals on an old
  turn reference. With `speech_to_text.vad: true`, Silero owns onset and
  end. Nonempty text can still open a turn after a missed onset. Provider
  finals contribute segments to the same turn. Silero confirms silence after
  512 ms. The runtime then allows 300 ms for speech to resume, giving about
  0.8 seconds of local silence in total. Verify that speech resuming during
  the window continues the same turn.
  [Call settings](../usage/call-specs.md),
  [input and caller turns](speech-runtime.md#input-and-caller-turns)
- **Test local turn settlement.** When the resume window expires with
  committed text and no open segment, the turn ends immediately. Otherwise
  the runtime sends `input_activity(pid, :ended)` in audio order only when
  the inner mode declares `turn_finalize?`. With or without that command,
  test a final arriving during the wait and expiry with the latest text,
  possibly empty. The default final wait is 1 s. Later audio continues on
  the same stream.
  [Turn state machine](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/local_turn_end.ex),
  [runtime defaults](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/conversational_stt.ex)
- **Prove finite input if recognizing agent output.** Match the STS output
  format exactly. Declare `finite_input?: true` and implement bounded
  `finish_input/1` after the last admitted chunk. A return of `:ok`
  acknowledges acceptance. Flush all segments, emit their final
  `:turn_ended` events, then emit one fieldless `:input_finished`. Test
  repeated finish requests and the absence of later audio or recognition
  events. Leave the flag false until the adapter can prove completion.
  [Admission](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/plan_startup/output_stt_format.ex),
  [finite-input contract](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/stt_provider.ex)
- **Verify a saved call.** Run the common speech contract checks and an
  encoded protocol fixture. Exercise two turns, silence and resumed speech
  in a saved room with the selected service. Confirm the configured language
  behavior, cumulative transcripts and usage attribution.
  [Speech checks](ai-model-integration-checklist.md#shared-speech-checks)

## Provider-specific deviations and reusable handling

Map provider commits and endpoints to the existing transcript segment and
turn contracts. With local VAD, reuse the shared turn settlement logic.

| Integration | Difference and Vxpipe handling |
| --- | --- |
| ElevenLabs Scribe | Manual commit uses `:local_gap` and counts idle PCM toward its 20 s wire commit budget. Only continuous (VAD-commit) mode advertises per-turn finalization. It accumulates committed segments, requests a flush after a subsequent draft stays stable for 1.5 s by default, and settles on an empty provider keepalive after committed text when no draft remains. [Manual session](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/elevenlabs/stt_session.ex), [continuous session](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/elevenlabs/continuous_stt.ex) |
| Deepgram Flux | The saved `flux` alias with `["en"]` selects `flux-general-en` without hints. An empty selection uses `flux-general-multi` without hints. Other supported selections use the multilingual model with one `language_hint` per code. `EagerEndOfTurn` maps to `:eager_turn_ended`, `TurnResumed` to `:turn_resumed` and `EndOfTurn` to `:turn_ended`. Local finalization uses `ForceEndTurn`. [Wire fixture](../../../apps/vxpipe_call_engine/test/vxpipe/providers/deepgram/flux_languages_test.exs), [turn events](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/deepgram/flux.ex), [socket](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/deepgram/stt_socket.ex) |
| Gemini Transcribe Live | Local finalization sends `audioStreamEnd` for an active utterance. The adapter waits for both activity end and final text before emitting the provider turn end. Test either arrival order. [STT session](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/google/stt_session.ex) |
| AssemblyAI, Sarvam and Inworld | Local VAD selects manual turn detection. Only that mode advertises per-turn finalization. AssemblyAI flushes buffered audio before `ForceEndpoint`. Sarvam sends `speech_end` and Inworld sends `endTurn` when audio has arrived since the boundary. [AssemblyAI](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/assemblyai/stt_session.ex), [Sarvam](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/sarvam/stt_socket.ex), [Inworld](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/inworld/stt_socket.ex) |
| Fish Audio | Per-turn finalization sends `finalize`. A `draft` updates the transcript and a `committed` event ends the provider turn. Finishing the stream sends `audio_done`. Terminal proof requires `session_done` with no open turn followed by a normal or no-status peer close. [Commands](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/fish_audio/stt_socket.ex), [turn events](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/fish_audio/stt_turns.ex), [terminal proof](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/fish_audio/stt_session.ex) |
| Cartesia Ink and Soniox | Both support finite input and leave per-turn finalization disabled. Local VAD uses the bounded wait for unsettled text. Soniox's final `<end>` marker closes an open provider turn with the committed text. [Ink descriptor](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/cartesia/stt_session.ex), [Soniox descriptor](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/soniox/stt_session.ex), [marker handling](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/soniox/stt_turns.ex) |
| Morse Code API | Vxpipe requests a VAD commit after 840 ms of PCM silence, longer than the 420 ms word gap. A nonempty committed segment ends the provider turn. Inactivity leaves a draft provisional. Local VAD uses the bounded wait for unsettled text. [Wire profile](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/morse_code_api/stt.ex), [turn handling](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/morse_code_api/stt_session.ex) |
