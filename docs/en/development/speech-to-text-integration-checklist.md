---
title: Speech-to-text integration checklist
description: Realtime recognition, turn ownership, language hints and finite-stream settlement.
---

Apply the [shared connection, release and speech checks](ai-model-integration-checklist.md).

- **Qualify realtime input.** Verify the streaming model, codec and framing.
  Map accepted language hints and auto-detection by model and region. Test
  unsupported hints and any mapping from a saved ID to a wire variant.
- **Verify both local VAD modes.** With local VAD off, the first nonempty
  transcript opens the turn and the recognizer endpoint closes it. With
  `speech_to_text.vad: true`, local Silero owns onset and end. Provider
  finals contribute segments inside the local turn. Record the provider's
  own endpointing and whether the adapter can explicitly finalize when
  local speech ends. Test the bounded wait on providers without a finalize
  command. [Input and caller turns](speech-runtime.md#input-and-caller-turns)
- **Settle transcripts.** Exercise silence, interim replacement, multiple
  segments, short pauses, resumed speech, and late finals. Prove a finite
  stream drains through ordered finals and a terminal acknowledgement.
- **Verify a saved call.** Exercise two turns, including silence and resumed
  speech, and confirm the configured language, transcript and usage.
  Exercise finite input separately if the adapter supports recognizing
  agent output.

## Provider-specific deviations and reusable handling

Map provider commits and endpoints to the existing transcript segment and
turn contracts. For local turn control, use ordered finalization when the
adapter can signal it, or use the shared bounded final wait.

| Integration | Difference and Vxpipe handling |
| --- | --- |
| ElevenLabs Scribe | Continuous Scribe can force intermediate commits. Vxpipe assembles the segments and uses provider silence with no pending draft as the default turn boundary. With local VAD, it can send an ordered commit for final text. [Scribe runtime](speech-runtime.md#input-and-caller-turns) |
| Deepgram Flux | Flux reports tentative endpoints and resumed speech. Vxpipe maps those separately from the terminal turn and uses `ForceEndTurn` for local VAD finalization. The saved `flux` alias maps to `flux-general-multi`, which accepts supported language hints. `flux-general-en` takes no hints. [Flux STT adapter](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/deepgram/flux.ex), [language fixtures](../../../apps/vxpipe_call_engine/test/vxpipe/providers/deepgram/flux_languages_test.exs) |
| Gemini Transcribe Live | With local VAD, Vxpipe maps the finalization request to `audioStreamEnd`. Provider transcript and activity events still have their own semantics. [Google STT adapter](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/google/stt.ex) |
| Cartesia Ink and Morse | There is no explicit per-turn finalize command. The local turn waits briefly for a final and settles with the latest available text on expiry. [Call spec VAD behavior](../usage/call-specs.md) |
