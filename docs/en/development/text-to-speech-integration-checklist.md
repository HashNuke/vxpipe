---
title: Text-to-speech integration checklist
description: Model and voice compatibility, streaming synthesis, and playback acceptance.
---

Apply the [shared connection, release and speech checks](ai-model-integration-checklist.md).

- **Expose voice support.** Declare whether the model has a fixed voice,
  named choices, an account-scoped catalog, or a validated custom ID. Verify
  defaults, participant overrides, and opening audio in the shared picker.
  Use documented filters and safe previews where supported. Preserve saved
  IDs and labels across catalog misses.
- **Map the saved selection.** Keep the model, voice and language distinct.
  Validate the combination and test the exact provider request. Where a
  wire model ID encodes voice or language, construct it from validated
  attributes inside the adapter. Verify language defaults and unsupported
  voice/model combinations.
- **Synthesize and settle.** Qualify streaming HTTP for playback of submitted
  text or bidirectional streaming for incremental text. Exercise text
  boundaries, flush, generation completion, sink completion, and one credited
  chunk at a time. Verify cancellation during playback, late audio and a
  clean next reply after acknowledgement or socket replacement.
- **Verify a saved call.** Check that the selected voice speaks the opening
  and ordinary replies. Measure first audio and phrase gaps. Check usage
  from the provider's native stream without inflating it during resampling.

## Provider-specific deviations and reusable handling

Use the shared picker and cache for account-visible voices. For composite
wire IDs, retain separate saved fields and assemble the ID in the adapter
from the provider's validated options.

| Integration | Difference and Vxpipe handling |
| --- | --- |
| ElevenLabs | Voice discovery follows account access. The adapter caches the paged catalog by credential, filters by model compatibility, and exposes language, gender and accent filters. The saved ID is sent unchanged. [Voice adapter](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/elevenlabs/voices.ex) |
| Google AI Studio | Standalone Gemini TTS streams submitted text over HTTP. The model stays separate from the named voice, such as `Kore`, and the language hint. [TTS adapter](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/google/tts.ex) |
| Deepgram Flux | The saved selection uses model `flux` and a voice such as `hannah`. The current English adapter validates the voice and constructs `flux-hannah-en` for the wire request. It sends a played-audio offset when interrupting. [Flux TTS adapter](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/deepgram/flux_text_to_speech.ex), [session fixtures](../../../apps/vxpipe_call_engine/test/vxpipe/providers/deepgram/flux_text_to_speech_session_test.exs) |
