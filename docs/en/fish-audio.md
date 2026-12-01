---
title: Fish Audio speech
description: Connect Fish Audio and configure its voices, synthesis, and transcription.
---

Open **Integrations → AI models → Fish Audio → Connect**, name the connection and enter the Fish API key. Use the same connection name for synthesis and transcription. A tenant connection takes precedence over a platform connection with the same name. Saving the masked key checks its local format. Account access to each model requires separate verification.

Select **S2.1-Pro** for text to speech. The voice picker searches public voices by title and language. Select **Workspace voices** to search voices visible to the connected account. Vxpipe saves the reference ID separately from the synthesis engine. If a saved voice becomes unavailable, select an accessible replacement. Opening audio and agent speech use 24 kHz mono PCM.

Conversation languages select the first supported normalization locale. Mexican Spanish and Taiwanese Mandarin use their own normalization rules. Empty preferences and unsupported locales use automatic normalization. This setting controls how numbers, dates and units are read. The voice determines the sound.

**Transcribe Stream 1 (preview)** requires preview access. It accepts 16 kHz mono PCM, detects language automatically and revises partial transcripts until the server commits the turn. The upstream recognizer uses silence-based turn detection. No language hint is sent.

Hosted acceptance is pending. The operator can run the tagged speech and voice catalog cases with `bin/livetests run --only live_fish_audio` once credentials and account access are available. The recognition case reads the committed synthetic “The final word is telescope” clip.

[Fish Audio API keys](https://docs.fish.audio/developer-guide/getting-started/api-key) · [Streaming synthesis](https://docs.fish.audio/api-reference/endpoint/websocket/tts-live) · [Preview transcription](https://docs.fish.audio/api-reference/endpoint/websocket/asr-realtime)
