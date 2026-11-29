defmodule Vxpipe.CallEngine.TextToSpeechRuntime do
  @moduledoc false

  alias Vxpipe.Providers.Deepgram.FluxTextToSpeech
  alias Vxpipe.Providers.Deepgram.TTSSession, as: FluxSession
  alias Vxpipe.Providers.Rime.{TTS, TTSSession}
  alias Vxpipe.Providers.Google.TTS, as: GoogleTTS
  alias Vxpipe.Providers.Zenmux.TTS, as: ZenmuxTTS
  alias Vxpipe.Providers.Google.TTSSession, as: GoogleTTSSession
  alias Vxpipe.Providers.Zenmux.TTSSession, as: ZenmuxTTSSession
  alias Vxpipe.Providers.Soniox.TTS, as: SonioxTTS
  alias Vxpipe.Providers.Inworld.TTS, as: InworldTTS
  alias Vxpipe.Providers.Inworld.TTSSession, as: InworldTTSSession
  alias Vxpipe.Providers.Sarvam.TTS, as: SarvamTTS
  alias Vxpipe.Providers.Sarvam.TTSSession, as: SarvamTTSSession
  alias Vxpipe.Providers.AssemblyAI.TTS, as: AssemblyAITTS
  alias Vxpipe.Providers.AssemblyAI.TTSSession, as: AssemblyAITTSSession
  alias Vxpipe.Providers.Cartesia.TTS, as: CartesiaTTS
  alias Vxpipe.Providers.Soniox.TTSSession, as: SonioxTTSSession
  alias Vxpipe.Providers.Mistral.TTS, as: MistralTTS
  alias Vxpipe.Providers.Mistral.TTSSession, as: MistralTTSSession
  alias Vxpipe.Providers.MiniMax.TTS, as: MiniMaxTTS
  alias Vxpipe.Providers.MiniMax.TTSSession, as: MiniMaxTTSSession
  alias Vxpipe.Providers.FishAudio.TTS, as: FishAudioTTS
  alias Vxpipe.Providers.Cartesia.TTSSession, as: CartesiaTTSSession
  alias Vxpipe.Providers.FishAudio.TTSSession, as: FishAudioTTSSession
  alias Vxpipe.Providers.ElevenLabs.TTS, as: ElevenLabsTTS
  alias Vxpipe.Providers.ElevenLabs.TTSSession, as: ElevenLabsTTSSession

  alias Vxpipe.Providers.MorseCodeApi.TTS, as: MorseCodeApiTTS
  alias Vxpipe.Providers.MorseCodeApi.TTSSession, as: MorseCodeApiTTSSession

  @derive {Inspect, only: [:maximum_requests, :asset_cache_identity]}
  @enforce_keys [
    :provider,
    :provider_private,
    :maximum_requests,
    :asset_cache_identity,
    :call_id,
    :participant_id,
    :activation_id,
    :usage_provider
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          provider: {module(), keyword()},
          provider_private: keyword(),
          maximum_requests: pos_integer(),
          asset_cache_identity: map(),
          call_id: String.t(),
          participant_id: String.t(),
          activation_id: String.t() | nil,
          usage_provider: Vxpipe.CallEngine.Usage.ProviderContext.t()
        }

  def provider({AssemblyAITTSSession, %AssemblyAITTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.AssemblyAI.TTSSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = AssemblyAITTS.settings(config)

      with {:ok, descriptor} <- AssemblyAITTSSession.configure(public) do
        {:ok, {AssemblyAITTSSession, public},
         [config: config, wire_module: wire_module, wire_options: wire_options], descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({SarvamTTSSession, %SarvamTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         nil <- Keyword.get(settings, :wire_module),
         nil <- Keyword.get(settings, :wire_options),
         request_module when is_atom(request_module) <-
           Keyword.get(settings, :request_module, Vxpipe.Providers.Sarvam.TTSRequest) do
      public = SarvamTTS.settings(config)

      with {:ok, descriptor} <- SarvamTTSSession.configure(public) do
        {:ok, {SarvamTTSSession, public}, [config: config, request_module: request_module],
         descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({InworldTTSSession, %InworldTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.CallEngine.Speech.ContextTTSSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = InworldTTS.settings(config)

      with {:ok, descriptor} <- InworldTTSSession.configure(public) do
        {:ok, {InworldTTSSession, public},
         [config: config, wire_module: wire_module, wire_options: wire_options], descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({FluxSession, %FluxTextToSpeech{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(
             settings,
             :wire_module,
             Vxpipe.Providers.Deepgram.TTSSocket
           ),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = [model: config.model, encoding: config.encoding, sample_rate: config.sample_rate]

      with {:ok, descriptor} <- FluxSession.configure(public) do
        {:ok, {FluxSession, public},
         [config: config, wire_module: wire_module, wire_options: wire_options], descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({TTSSession, %TTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.Rime.TTSSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = TTS.settings(config)

      with {:ok, descriptor} <- TTSSession.configure(public) do
        {:ok, {TTSSession, public},
         [config: config, wire_module: wire_module, wire_options: wire_options], descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({MiniMaxTTSSession, %MiniMaxTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         nil <- Keyword.get(settings, :wire_module),
         nil <- Keyword.get(settings, :wire_options),
         request_module when is_atom(request_module) <-
           Keyword.get(settings, :request_module, Vxpipe.Providers.MiniMax.TTSRequest) do
      public = MiniMaxTTS.settings(config)

      with {:ok, descriptor} <- MiniMaxTTSSession.configure(public) do
        {:ok, {MiniMaxTTSSession, public}, [config: config, request_module: request_module],
         descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({ZenmuxTTSSession, %ZenmuxTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         nil <- Keyword.get(settings, :wire_module),
         nil <- Keyword.get(settings, :wire_options),
         request_module when is_atom(request_module) <-
           Keyword.get(settings, :request_module, Vxpipe.Providers.Zenmux.TTSRequest) do
      public = ZenmuxTTS.settings(config)

      with {:ok, descriptor} <- ZenmuxTTSSession.configure(public) do
        {:ok, {ZenmuxTTSSession, public}, [config: config, request_module: request_module],
         descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({GoogleTTSSession, %GoogleTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         nil <- Keyword.get(settings, :wire_module),
         nil <- Keyword.get(settings, :wire_options),
         request_module when is_atom(request_module) <-
           Keyword.get(settings, :request_module, Vxpipe.Providers.Google.TTSRequest) do
      public = GoogleTTS.settings(config)

      with {:ok, descriptor} <- GoogleTTSSession.configure(public) do
        {:ok, {GoogleTTSSession, public}, [config: config, request_module: request_module],
         descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({FishAudioTTSSession, %FishAudioTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         nil <- Keyword.get(settings, :wire_module),
         nil <- Keyword.get(settings, :wire_options),
         request_module when is_atom(request_module) <-
           Keyword.get(settings, :request_module, Vxpipe.Providers.FishAudio.TTSRequest) do
      public = FishAudioTTS.settings(config)

      with {:ok, descriptor} <- FishAudioTTSSession.configure(public) do
        {:ok, {FishAudioTTSSession, public}, [config: config, request_module: request_module],
         descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({MistralTTSSession, %MistralTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.Mistral.TTSSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = MistralTTS.settings(config)

      with {:ok, descriptor} <- MistralTTSSession.configure(public) do
        {:ok, {MistralTTSSession, public},
         [config: config, wire_module: wire_module, wire_options: wire_options], descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({SonioxTTSSession, %SonioxTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.CallEngine.Speech.ContextTTSSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = SonioxTTS.settings(config)

      with {:ok, descriptor} <- SonioxTTSSession.configure(public) do
        {:ok, {SonioxTTSSession, public},
         [config: config, wire_module: wire_module, wire_options: wire_options], descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({CartesiaTTSSession, %CartesiaTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.CallEngine.Speech.ContextTTSSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = CartesiaTTS.settings(config)

      with {:ok, descriptor} <- CartesiaTTSSession.configure(public) do
        {:ok, {CartesiaTTSSession, public},
         [config: config, wire_module: wire_module, wire_options: wire_options], descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({ElevenLabsTTSSession, %ElevenLabsTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.CallEngine.Speech.ContextTTSSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = ElevenLabsTTS.settings(config)

      with {:ok, descriptor} <- ElevenLabsTTSSession.configure(public) do
        {:ok, {ElevenLabsTTSSession, public},
         [config: config, wire_module: wire_module, wire_options: wire_options], descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({MorseCodeApiTTSSession, %MorseCodeApiTTS{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.CallEngine.Speech.ContextTTSSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = [model: config.model, voice: config.voice, sample_rate: config.sample_rate]

      with {:ok, descriptor} <- MorseCodeApiTTSSession.configure(public) do
        {:ok, {MorseCodeApiTTSSession, public},
         [config: config, wire_module: wire_module, wire_options: wire_options], descriptor}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({provider, options} = selected, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         nil <- Keyword.get(settings, :wire_module),
         nil <- Keyword.get(settings, :wire_options),
         true <- function_exported?(provider, :configure, 1),
         {:ok, descriptor} <- provider.configure(options) do
      {:ok, selected, [], descriptor}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def descriptor_cache_identity(
        {MorseCodeApiTTSSession, %MorseCodeApiTTS{} = config},
        descriptor
      ),
      do:
        :crypto.hash(
          :sha256,
          :erlang.term_to_binary({descriptor.cache_identity, config.endpoint})
        )

  def descriptor_cache_identity(_selected, descriptor), do: descriptor.cache_identity

  def usage_identity(provider, options) do
    with true <- function_exported?(provider, :configure, 1),
         {:ok, descriptor} <- provider.configure(options) do
      {:ok,
       [
         name: identity_label(descriptor.usage_identity.provider),
         model: identity_label(descriptor.usage_identity.model)
       ]}
    else
      _invalid -> {:error, :invalid_usage_identity}
    end
  end

  defp identity_label(value) when is_atom(value), do: Atom.to_string(value)
  defp identity_label(value) when is_binary(value), do: value
end
