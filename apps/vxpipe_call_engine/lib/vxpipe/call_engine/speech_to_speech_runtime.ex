defmodule Vxpipe.CallEngine.SpeechToSpeechRuntime do
  @moduledoc "Resolved agent speech-to-speech provider with private credential material."

  alias Vxpipe.CallEngine.Usage.ProviderContext
  alias Vxpipe.CallEngine.PlanStartup.SpeechToSpeechActivation
  alias Vxpipe.Providers.Google.{STS, STSSession}
  alias Vxpipe.Providers.OpenAI.{GPTLive, GPTLiveSession}
  alias Vxpipe.Providers.ElevenLabs.{Realtime, RealtimeOpening, RealtimeSession}

  @derive {Inspect, only: [:call_id, :participant_id, :activation_id, :usage_provider]}
  @enforce_keys [
    :provider,
    :provider_private,
    :call_id,
    :participant_id,
    :activation_id,
    :usage_provider
  ]
  defstruct @enforce_keys ++
              [
                guardrails: nil,
                tool_registry: nil,
                tool_invocation_options: nil,
                remote_mcp: nil,
                output_speech_to_text: nil,
                output_speech_to_text_private: []
              ]

  @type t :: %__MODULE__{
          provider: {module(), keyword()},
          provider_private: keyword(),
          call_id: String.t(),
          participant_id: String.t(),
          activation_id: String.t() | nil,
          guardrails: nil | keyword(),
          tool_registry: nil | Vxpipe.AgentRuntime.ToolRegistry.t(),
          tool_invocation_options: nil | keyword(),
          remote_mcp: nil | keyword(),
          usage_provider: ProviderContext.t(),
          output_speech_to_text: nil | {module(), keyword()},
          output_speech_to_text_private: keyword()
        }

  def configure(STSSession, options) do
    with {:ok, _config} <- STS.new(options), do: {:ok, options}
  end

  def configure(GPTLiveSession, options) do
    with {:ok, _config} <- GPTLive.new(options), do: {:ok, options}
  end

  def configure(RealtimeSession, options) do
    with {:ok, _config} <- Realtime.new(options), do: {:ok, options}
  end

  def configure(provider, options) do
    with {:ok, _descriptor} <- provider.configure(options), do: {:ok, options}
  end

  def provider({provider, options} = selected, settings) do
    with nil <- Keyword.get(settings, :transport),
         nil <- Keyword.get(settings, :transport_options),
         nil <- Keyword.get(settings, :wire_module),
         nil <- Keyword.get(settings, :wire_options),
         true <- Code.ensure_loaded?(provider),
         true <- function_exported?(provider, :configure, 1),
         {:ok, _descriptor} <- provider.configure(options) do
      {:ok, selected, []}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def provider({STSSession, options}, settings, %SpeechToSpeechActivation{} = activation) do
    tools =
      Enum.map(activation.tools, fn tool ->
        %{
          "name" => tool.name,
          "description" => tool.description,
          "parametersJsonSchema" => tool.input_schema
        }
      end)

    with true <- Keyword.keyword?(options),
         false <- Keyword.has_key?(options, :system_prompt) or Keyword.has_key?(options, :tools),
         {:ok, config} <-
           STS.new(options ++ [system_prompt: activation.system_prompt, tools: tools]),
         public = [
           model: config.model,
           voice: config.voice,
           turn_control: config.turn_control,
           response_start?: true
         ],
         {:ok, selected, []} <- provider({STSSession, public}, settings) do
      {:ok, selected, [config: config]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  rescue
    _exception -> {:error, :invalid_configuration}
  end

  def provider({GPTLiveSession, options}, settings, %SpeechToSpeechActivation{} = activation) do
    tools =
      Enum.map(activation.tools, fn tool ->
        %{
          "name" => tool.name,
          "description" => tool.description,
          "parametersJsonSchema" => tool.input_schema
        }
      end)

    with true <- Keyword.keyword?(options),
         false <- Keyword.has_key?(options, :system_prompt) or Keyword.has_key?(options, :tools),
         {:ok, config} <-
           GPTLive.new(options ++ [system_prompt: activation.system_prompt, tools: tools]),
         public = [
           model: config.model,
           voice: config.voice,
           backend_model: config.backend_model,
           input_sample_rate: config.input_sample_rate,
           output_sample_rate: config.output_sample_rate
         ],
         {:ok, selected, []} <- provider({GPTLiveSession, public}, settings) do
      {:ok, selected, [config: config]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  rescue
    _exception -> {:error, :invalid_configuration}
  end

  def provider({RealtimeSession, options}, settings, %SpeechToSpeechActivation{} = activation) do
    tools =
      Enum.map(activation.tools, fn tool ->
        %{
          "name" => tool.name,
          "description" => tool.description,
          "parametersJsonSchema" => tool.input_schema
        }
      end)

    with true <- Keyword.keyword?(options),
         false <- Keyword.has_key?(options, :system_prompt) or Keyword.has_key?(options, :tools),
         {:ok, config} <-
           Realtime.new(
             options ++
               [
                 system_prompt:
                   RealtimeOpening.session_instructions(
                     activation.system_prompt,
                     activation.fixed_opening
                   ),
                 tools: tools
               ]
           ),
         public =
           Realtime.language_options(config.language) ++
             [model: config.model, voice: config.voice, turn_control: "provider"],
         {:ok, selected, []} <- provider({RealtimeSession, public}, settings) do
      {:ok, selected, [config: config]}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  rescue
    _exception -> {:error, :invalid_configuration}
  end

  def provider(selected, settings, %SpeechToSpeechActivation{} = activation) do
    with {:ok, selected, private} <- provider(selected, settings) do
      {:ok, selected, Keyword.put(private, :activation, activation)}
    end
  end

  def usage_identity(provider, options) do
    with true <- Code.ensure_loaded?(provider),
         true <- function_exported?(provider, :configure, 1),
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
