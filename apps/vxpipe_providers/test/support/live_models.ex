defmodule Vxpipe.Providers.LiveModels do
  @moduledoc "Reviewed, fixed models for the opt-in provider acceptance lane."

  @models %{
    "inworld" => %{model: "openai/gpt-5", env: "INWORLD_API_KEY", specific: %{}},
    "sarvam" => %{model: "sarvam-105b", env: "SARVAM_API_KEY", specific: %{}},
    "zenmux" => %{model: "openai/gpt-4o", env: "ZENMUX_API_KEY", specific: %{}},
    "google" => %{model: "gemini-3.5-flash-lite", env: "GEMINI_API_KEY", specific: %{}},
    "openai" => %{model: "gpt-6-luna", env: "OPENAI_API_KEY", specific: %{}},
    "deepseek" => %{
      model: "deepseek-flash",
      env: "DEEPSEEK_API_KEY",
      specific: %{"thinking" => "disabled"}
    },
    "openrouter" => %{
      model: "google/gemini-3.5-flash-lite",
      env: "OPENROUTER_API_KEY",
      specific: %{}
    },
    "mistral" => %{model: "mistral-small-latest", env: "MISTRAL_API_KEY", specific: %{}},
    "fireworks" => %{
      model: "accounts/fireworks/models/nemotron-lightning-3p5-30b-a3b",
      env: "FIREWORKS_API_KEY",
      specific: %{}
    }
  }

  @speech %{
    "zenmux" => %{tts: "google/gemini-3.1-flash-tts-preview", tts_voice: "Puck"},
    "inworld" => %{stt: "inworld/inworld-stt-1", tts: "inworld-tts-2", tts_voice: "Ashley"},
    "sarvam" => %{stt: "saaras:v4", tts: "bulbul:v4-flash", tts_voice: "simran_en_customer"},
    "minimax" => %{tts: "speech-2.8-turbo", tts_voice: "English_expressive_narrator"},
    "fish_audio" => %{
      stt: "transcribe-stream-1",
      tts: "s2.1-pro",
      tts_voice: "9a9cf47702da476aa4629e2506d4a857"
    },
    "google" => %{sts: "gemini-3.8-live"},
    "elevenlabs" => %{
      stt: "scribe_v2_realtime",
      sts_backend: "gemini-3.5-flash-lite",
      sts_tts: "eleven_v4_turbo",
      tts: "eleven_flash_v2_5",
      tts_voice: "JBFqnCBsd6RMkjVDRZzb"
    },
    "assemblyai" => %{
      stt: "assemblyai-stt-3-7-realtime-agent",
      tts: "assemblyai-tts-1",
      tts_voice: "aai-kyla"
    },
    "cartesia" => %{
      stt: "ink-2",
      tts: "sonic-3.6",
      tts_voice: "db6b0ed5-d5d3-463d-ae85-518a07d3c2b4"
    },
    "deepgram" => %{
      stt: "flux-general-multi",
      stt_en: "flux-general-en",
      tts: "flux-haley-en",
      fixture_tts: "aura-2-thalia-en"
    },
    "openai" => %{sts: "gpt-live-1", backend: "gpt-6-luna"}
  }

  def llm(provider), do: Map.fetch!(@models, provider)
  def speech(provider, kind), do: @speech |> Map.fetch!(provider) |> Map.fetch!(kind)
end
