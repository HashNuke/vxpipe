defmodule Vxpipe.CallEngine.SpeechToTextRuntime do
  @moduledoc false

  alias Vxpipe.Providers.Deepgram.Flux
  alias Vxpipe.Providers.Deepgram.STTSession, as: FluxSession
  alias Vxpipe.Providers.Google.STT, as: GoogleSTT
  alias Vxpipe.Providers.Google.STTSession, as: GoogleSTTSession
  alias Vxpipe.Providers.Soniox.STT, as: SonioxSTT
  alias Vxpipe.Providers.Inworld.STT, as: InworldSTT
  alias Vxpipe.Providers.Inworld.STTSession, as: InworldSTTSession
  alias Vxpipe.Providers.Sarvam.STT, as: SarvamSTT
  alias Vxpipe.Providers.Sarvam.STTSession, as: SarvamSTTSession
  alias Vxpipe.Providers.AssemblyAI.STT, as: AssemblyAISTT
  alias Vxpipe.Providers.AssemblyAI.STTSession, as: AssemblyAISTTSession
  alias Vxpipe.Providers.Cartesia.STT, as: CartesiaSTT
  alias Vxpipe.Providers.Soniox.STTSession, as: SonioxSTTSession
  alias Vxpipe.Providers.Mistral.STT, as: MistralSTT
  alias Vxpipe.Providers.Mistral.STTSession, as: MistralSTTSession
  alias Vxpipe.Providers.FishAudio.STT, as: FishAudioSTT
  alias Vxpipe.Providers.Cartesia.STTSession, as: CartesiaSTTSession
  alias Vxpipe.Providers.FishAudio.STTSession, as: FishAudioSTTSession
  alias Vxpipe.Providers.ElevenLabs.{Scribe, STTSession}
  alias Vxpipe.Providers.MorseCodeApi.STT, as: MorseCodeApiSTT
  alias Vxpipe.Providers.MorseCodeApi.STTSession, as: MorseCodeApiSTTSession

  @derive {Inspect, only: [:call_id, :participant_id, :activation_id, :usage_provider]}
  @enforce_keys [
    :provider,
    :provider_private,
    :media_ingress,
    :call_id,
    :participant_id,
    :activation_id,
    :usage_provider
  ]
  defstruct @enforce_keys ++ [activity_agent_id: nil]

  @type t :: %__MODULE__{
          provider: {module(), term()},
          provider_private: keyword(),
          media_ingress: keyword(),
          call_id: String.t(),
          participant_id: String.t(),
          activation_id: String.t() | nil,
          usage_provider: Vxpipe.CallEngine.Usage.ProviderContext.t(),
          activity_agent_id: String.t() | nil
        }

  @doc false
  def conversation(
        %Vxpipe.CallEngine.CallSpec.CapabilitySelection{kind: :speech_to_text, vad: vad},
        {provider, options},
        private
      )
      when is_boolean(vad) do
    public = [provider: provider, options: options, vad: vad]

    with {:ok, _descriptor} <- Vxpipe.CallEngine.Speech.ConversationalSTT.configure(public) do
      settings = [
        recognizer: provider,
        recognizer_options: options,
        recognizer_private: private,
        activity_options: Keyword.get(private, :activity_options, [])
      ]

      # Voxtral may take 3 s to end a turn plus its 480 ms text delay.
      settings =
        if vad and provider == MistralSTTSession,
          do: Keyword.put(settings, :final_wait_ms, 4_000),
          else: settings

      {:ok, {Vxpipe.CallEngine.Speech.ConversationalSTT, public}, settings}
    end
  end

  # Persisted pre-change plans do not contain the common field. Preserve their
  # existing native onset/manual Scribe behavior instead of rewriting a pin.
  def conversation(_historical_selection, provider, private), do: {:ok, provider, private}

  def provider({AssemblyAISTTSession, %AssemblyAISTT{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.AssemblyAI.STTSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = AssemblyAISTT.settings(config)

      {:ok, {AssemblyAISTTSession, public},
       [config: config, wire_module: wire_module, wire_options: wire_options]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({SarvamSTTSession, %SarvamSTT{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.Sarvam.STTSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = SarvamSTT.settings(config)

      {:ok, {SarvamSTTSession, public},
       [config: config, wire_module: wire_module, wire_options: wire_options]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({InworldSTTSession, %InworldSTT{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.Inworld.STTSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = InworldSTT.settings(config)

      {:ok, {InworldSTTSession, public},
       [config: config, wire_module: wire_module, wire_options: wire_options]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({FluxSession, %Flux{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.Deepgram.STTSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = Flux.public_options(config)

      {:ok, {FluxSession, public},
       [config: config, wire_module: wire_module, wire_options: wire_options]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({GoogleSTTSession, %GoogleSTT{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.Google.STTSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public =
        GoogleSTT.settings_options(config.languages) ++
          [model: config.model, encoding: config.encoding, sample_rate: config.sample_rate]

      {:ok, {GoogleSTTSession, public},
       [config: config, wire_module: wire_module, wire_options: wire_options]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({MistralSTTSession, %MistralSTT{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.Mistral.STTSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = [
        language: config.language,
        model: config.model,
        encoding: config.encoding,
        sample_rate: config.sample_rate
      ]

      {:ok, {MistralSTTSession, public},
       [config: config, wire_module: wire_module, wire_options: wire_options]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({SonioxSTTSession, %SonioxSTT{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.Soniox.STTSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = SonioxSTT.settings(config)

      {:ok, {SonioxSTTSession, public},
       [config: config, wire_module: wire_module, wire_options: wire_options]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({CartesiaSTTSession, %CartesiaSTT{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.Cartesia.STTSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = CartesiaSTT.settings_options(config)

      {:ok, {CartesiaSTTSession, public},
       [config: config, wire_module: wire_module, wire_options: wire_options]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({FishAudioSTTSession, %FishAudioSTT{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.FishAudio.STTSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = [model: config.model, encoding: config.encoding, sample_rate: config.sample_rate]

      {:ok, {FishAudioSTTSession, public},
       [config: config, wire_module: wire_module, wire_options: wire_options]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({STTSession, %Scribe{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) and not is_nil(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.ElevenLabs.ScribeSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         activity_options when is_list(activity_options) <-
           Keyword.get(settings, :activity_options, []),
         true <- Keyword.keyword?(wire_options) and Keyword.keyword?(activity_options) do
      {:ok, {STTSession, scribe_options(config)},
       [
         config: config,
         wire_module: wire_module,
         wire_options: wire_options,
         activity_options: activity_options
       ]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({MorseCodeApiSTTSession, %MorseCodeApiSTT{} = config}, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         wire_module when is_atom(wire_module) and not is_nil(wire_module) <-
           Keyword.get(settings, :wire_module, Vxpipe.Providers.MorseCodeApi.STTSocket),
         wire_options when is_list(wire_options) <- Keyword.get(settings, :wire_options, []),
         true <- Keyword.keyword?(wire_options) do
      public = [model: config.model, encoding: config.encoding, sample_rate: config.sample_rate]

      {:ok, {MorseCodeApiSTTSession, public},
       [config: config, wire_module: wire_module, wire_options: wire_options]}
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
         {:ok, _descriptor} <- provider.configure(options) do
      {:ok, selected, []}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def usage_identity(AssemblyAISTTSession, %AssemblyAISTT{} = config) do
    usage_identity(AssemblyAISTTSession,
      model: config.model,
      encoding: config.encoding,
      sample_rate: config.sample_rate
    )
  end

  def usage_identity(SarvamSTTSession, %SarvamSTT{} = config) do
    usage_identity(SarvamSTTSession, SarvamSTT.settings(config))
  end

  def usage_identity(InworldSTTSession, %InworldSTT{} = config) do
    usage_identity(InworldSTTSession, InworldSTT.settings(config))
  end

  def usage_identity(FluxSession, %Flux{} = config) do
    usage_identity(
      FluxSession,
      model: config.model,
      encoding: config.encoding,
      sample_rate: config.sample_rate
    )
  end

  def usage_identity(GoogleSTTSession, %GoogleSTT{} = config) do
    usage_identity(GoogleSTTSession,
      model: config.model,
      encoding: config.encoding,
      sample_rate: config.sample_rate
    )
  end

  def usage_identity(SonioxSTTSession, %SonioxSTT{} = config),
    do: usage_identity(SonioxSTTSession, SonioxSTT.settings(config))

  def usage_identity(MistralSTTSession, %MistralSTT{} = config) do
    usage_identity(MistralSTTSession,
      model: config.model,
      encoding: config.encoding,
      sample_rate: config.sample_rate
    )
  end

  def usage_identity(CartesiaSTTSession, %CartesiaSTT{} = config) do
    usage_identity(CartesiaSTTSession,
      model: config.model,
      encoding: config.encoding,
      sample_rate: config.sample_rate
    )
  end

  def usage_identity(FishAudioSTTSession, %FishAudioSTT{} = config) do
    usage_identity(FishAudioSTTSession,
      model: config.model,
      encoding: config.encoding,
      sample_rate: config.sample_rate
    )
  end

  def usage_identity(STTSession, %Scribe{} = config),
    do: usage_identity(STTSession, scribe_options(config))

  def usage_identity(MorseCodeApiSTTSession, %MorseCodeApiSTT{} = config),
    do:
      usage_identity(MorseCodeApiSTTSession,
        model: config.model,
        encoding: config.encoding,
        sample_rate: config.sample_rate
      )

  def usage_identity(provider, options) do
    cond do
      function_exported?(provider, :configure, 1) ->
        with {:ok, descriptor} <- provider.configure(options) do
          {:ok,
           [
             name: identity_label(descriptor.usage_identity.provider),
             model: identity_label(descriptor.usage_identity.model)
           ]}
        end

      function_exported?(provider, :usage_identity, 1) ->
        case provider.usage_identity(options) do
          identity when is_list(identity) -> {:ok, identity}
          _invalid -> {:error, :invalid_usage_identity}
        end

      true ->
        {:error, :invalid_usage_identity}
    end
  end

  defp identity_label(value) when is_atom(value), do: Atom.to_string(value)
  defp identity_label(value) when is_binary(value), do: value

  defp scribe_options(config) do
    [
      model: config.model,
      encoding: config.encoding,
      sample_rate: config.sample_rate,
      language_code: config.language_code,
      secondary_languages: config.secondary_languages,
      commit_strategy: config.commit_strategy
    ]
  end
end
