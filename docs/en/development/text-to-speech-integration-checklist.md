---
title: Text-to-speech integration checklist
description: Model and voice compatibility, streaming synthesis, and playback acceptance.
---

Apply the [shared setup checks](ai-model-integration-checklist.md) and the
[speech adapter checklist](providers-and-integrations.md#speech-adapter-checklist).

- **Register the model and session.** Bind the registered provider’s
  `:tts` manifest entry to a `Speech.TTSProvider`. Implement pure
  `models/0` and `configure/1`. Test that model IDs are unique, exactly
  one model is recommended and each configures successfully. Declare voices
  as absent, a list or free text. For selectable voices, name the option
  that stores the ID.
  [Manifest](../../../apps/vxpipe_providers/lib/vxpipe/providers/fish_audio.ex),
  [Provider contract](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/tts_provider.ex),
  [Catalog assertions](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/speech/model_catalog_test.exs)
- **Trace the saved selection through startup.** Resolve and validate the
  session in `CapabilityCatalog`. Map model, voice and resolved language
  separately. Test defaults, unsupported combinations and the exact wire
  request. Validate runtime options, resolve credentials privately and pass
  the constructed provider to `TextToSpeechRuntime.provider/2`.
  [Adapter lookup](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/capability_catalog.ex),
  [Private startup](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/plan_startup/speech_provider_resolution.ex),
  [Runtime binding](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/text_to_speech_runtime.ex)
- **Exercise the voice picker.** Connect the model’s finite, named or
  provider catalog. Test defaults, participant overrides and text openings.
  Save the ID under the declared option. On a catalog miss, retain the ID
  and show “Voice name unavailable” if no label resolves. Expose supported
  filters and previews through the catalog descriptor.
  [Catalog dispatch](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/voice_catalog.ex),
  [Option binding](../../../apps/vxpipe_console/assets/src/admin/callSpecEditor/capability-fields.tsx),
  [Picker fallback and selection](../../../apps/vxpipe_console/assets/src/admin/callSpecEditor/voice-field.tsx)
- **Choose the catalog policy.** Register remote catalogs in snapshot
  policy dispatch. Implement snapshot fetching for cached catalogs. Test
  credential isolation for `{:cached, :credential}` (ElevenLabs),
  provider-wide sharing for `{:cached, :public}` (Rime) and direct lookup
  for `:live` (Fish Audio), as applicable. Static named lists resolve
  locally. Calls authorizes the binding before cache dispatch.
  [Policies and fetchers](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/voice_catalog/snapshot.ex),
  [Authorization](../../../apps/vxpipe_calls/lib/vxpipe/calls/voice_catalog.ex)
- **Declare native output and readiness.** Return validated public settings,
  raw signed little-endian 16-bit mono PCM at the synthesis rate,
  `input_format: nil`, `endpointing: :none` and a 32-byte cache identity
  that varies with synthesis settings. Emit the declared readiness. Google
  (HTTP) and Fish Audio (WebSocket) declare `:initialized` with
  `:locally_measured` usage provenance. Flux declares
  `:provider_acknowledged` with `:provider_reported` provenance and emits
  ready on the provider’s connected signal.
  [Descriptor checks](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/descriptor.ex),
  [Flux ready event](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/deepgram/tts_session.ex)
- **Bound startup and synthesis.** Start provider and request workers under
  the allocation’s supervisors. Bind the channel before blocking I/O. Honor
  absolute startup and command deadlines. Submit one bounded, complete
  phrase per `speak`. The engine returns a request handle before provider
  acceptance. Check the correlated `input_submitted` or `failed` event.
  A provider returning `{:error, :busy}` declined the phrase. Test text
  splitting and flush where the wire protocol uses them.
  [Admission](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/session.ex),
  [Request worker](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/speech/request_tts_session.ex),
  [Split and flush fixture](../../../apps/vxpipe_call_engine/test/vxpipe/providers/sarvam/tts_session_test.exs)
- **Settle playback and interruption.** Deliver one native PCM chunk, then
  wait for its exact credit while servicing cancel and close. Check
  generation completion, sink acceptance and confirmed local playout
  separately. Fence the original request before stopping the sink. Cancel
  with credit outstanding, inject late audio and check that the terminal
  event matches the request. Verify a clean next phrase after cancellation
  or socket replacement, and teardown on owner loss.
  [Sink settlement](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/capability/text_to_speech_semantic_test.exs),
  [Late audio](../../../apps/vxpipe_call_engine/test/vxpipe/providers/deepgram/flux_text_to_speech_session_test.exs),
  [Replacement socket](../../../apps/vxpipe_call_engine/test/vxpipe/providers/fish_audio/tts_test.exs)
- **Verify duration and usage.** Count credit and generated bytes in native
  PCM. At playout the capability resamples to 48 kHz mono using cumulative
  input samples across chunks. Test multiple chunks under sink backpressure.
  Final attempt measurements are `:locally_measured` regardless of session
  provenance. Count characters in the input text and derive audio duration
  from native bytes at the synthesis rate.
  [Playout conversion](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/capability/text_to_speech.ex),
  [Format and credit fixture](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/capability/text_to_speech_format_test.exs),
  [Final measurements](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/usage/text_to_speech_attempt.ex)
- **Verify a saved call.** Run the common speech contract and an encoded
  local wire fixture, then the selected live or configured-service lane.
  Check the saved voice at startup, collect opening and reply audio at the
  sink, and verify the provider label on first-audio telemetry.
  [Common contract](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/speech/provider_contract_test.exs),
  [Configured playback](../../../apps/vxpipe_console/test/integration/mistral_configured_room_test.exs)

## Provider-specific deviations and reusable handling

Reuse the shared picker with the provider’s catalog policy. For composite
wire IDs, save model, voice and language separately and assemble the ID in
the adapter from validated fields.

| Integration | Difference and Vxpipe handling |
| --- | --- |
| ElevenLabs | The paged catalog offers gender, language and accent filters. For professional voices with a fine-tuning state map, TTS requires `"fine_tuned"` for the selected model. Direct lookup exempts Realtime Mini and Max and accepts entries without the map. The synthesis URL carries the saved voice ID unchanged. [Filters and paging](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/elevenlabs/voices.ex), [cached compatibility](../../../apps/vxpipe_calls/lib/vxpipe/calls/cached_voices.ex), [wire path](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/elevenlabs/tts.ex) |
| Google AI Studio and ZenMux | Google streams submitted text over HTTP with separate model, voice (default `Kore`) and optional language. Google checks voice syntax. ZenMux routes `google/gemini-3.1-flash-tts-preview`, shares Google’s picker entries and checks membership with `NamedVoices.gemini_voice?/1`. [Google validation](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/google/tts.ex), [ZenMux model](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/zenmux/tts.ex), [shared list](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/voice_catalog/named_voices.ex) |
| Deepgram Flux | The public `flux` model has a free-text voice (default `hannah`) with named picker suggestions. It accepts language selections `[]` and `["en"]`. The adapter builds `flux-<voice>-en` for voices of 1–64 bytes matching `[a-z][a-z0-9-]*` with no trailing hyphen. It skips catalog membership checks. Interrupts send cumulative, locally confirmed **session** playback in milliseconds. [Voice and wire ID](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/deepgram/flux_text_to_speech.ex), [language clauses](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/deepgram/speech.ex), [interrupt argument](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/deepgram/tts_session.ex) |
| Mistral and MiniMax | Decode provider framing before submitting PCM. Mistral treats WAV `data` sizes of `0` and `0xFFFFFFFF` as open-ended. MiniMax decodes mixed-case hex and checks for whole 16-bit samples. [WAV parser](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/mistral/wave_stream.ex), [PCM decoder](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/minimax/tts_request.ex) |
| Fish Audio and Sarvam | Check WebSocket handshake headers in the wire fixture. Fish Audio sends the selected model in the `model` header alongside bearer authentication. Sarvam sends the credential in `api-subscription-key`. [Fish Audio fixture](../../../apps/vxpipe_call_engine/test/vxpipe/providers/fish_audio/tts_test.exs), [Sarvam fixture](../../../apps/vxpipe_call_engine/test/vxpipe/providers/sarvam/tts_session_test.exs) |
