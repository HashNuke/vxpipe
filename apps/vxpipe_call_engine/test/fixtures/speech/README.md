# Speech activity reference

`silero_v6.2.3.f32` contains 130 little-endian float32 probabilities from the
official wrapper for the pinned model, processing the committed public
`vxpipe_providers/test/fixtures/deepgram/final_word_16k_mono_s16le.pcm` fixture.
The source model revision and checksum are recorded in
[the packaged model notice](../../../priv/speech/README.md).

These expected values verify the project-owned PCM normalization, input context,
ordered tensors and recurrent-state assembly. Irregular PCM chunking must retain
the same probabilities; a reset must reproduce the initial stream result.
The file contains no credentials or user audio.

## Recognition sentence

`quick-brown-fox.wav` is the original 24 kHz mono recording of “The quick
brown fox jumped over the lazy dog.” The Inworld, Soniox and Mistral standalone
recognition checks and the Soniox and Mistral configured-room checks use
`quick-brown-fox_16k_mono_s16le.pcm`, a 3.3-second copy resampled to 16 kHz and
saved as raw signed little-endian PCM.

```sh
ffmpeg -i quick-brown-fox.wav -ar 16000 -ac 1 -f s16le quick-brown-fox_16k_mono_s16le.pcm
```
