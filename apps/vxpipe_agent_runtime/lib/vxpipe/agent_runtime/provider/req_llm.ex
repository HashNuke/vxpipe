defmodule Vxpipe.AgentRuntime.Provider.ReqLLM do
  @moduledoc "The production ReqLLM provider boundary."

  @behaviour Vxpipe.AgentRuntime.ModelProvider

  alias Elixir.ReqLLM.{Response, StreamChunk, StreamResponse}

  alias Vxpipe.AgentRuntime.Provider.ReqLLM.{
    Config,
    DialogueOptions,
    GoogleObjectResponse,
    RequestProjection,
    ResponseNormalizer
  }

  @spec new(keyword()) :: {:ok, Config.t()} | {:error, :invalid_configuration}
  defdelegate new(options), to: Config

  @impl true
  defdelegate supports_protocol?(config, protocol, tools), to: DialogueOptions, as: :supports?

  @impl true
  def readiness(%Config{}), do: :ready
  def readiness(_uninitialized), do: :failed

  @spec streaming?(Config.t()) :: boolean()
  @impl true
  def streaming?(%Config{} = config), do: config.streaming

  @impl true
  def context_window_tokens(%Config{} = config), do: config.context_window_tokens

  @impl true
  def maximum_output_tokens(%Config{} = config), do: config.maximum_output_tokens

  @impl true
  def minimum_repair_output_tokens(%Config{reply_strategy: :google_object}), do: 200
  def minimum_repair_output_tokens(%Config{}), do: 1

  @doc false
  @spec prepare_request(Config.t(), Vxpipe.AgentRuntime.ModelRequest.t()) ::
          {term(), Elixir.ReqLLM.Context.t(), keyword()}
  defdelegate prepare_request(config, request), to: RequestProjection, as: :prepare

  @impl true
  def generate(%Config{} = config, request) do
    {model, context, options} = prepare_request(config, request)

    options =
      if config.reply_strategy == :google_object and request.reply_protocol == :mode_message_v1,
        do: GoogleObjectResponse.options(options),
        else: options

    case Elixir.ReqLLM.generate_text(model, context, options) do
      {:ok, %Response{} = response} ->
        ResponseNormalizer.normalize(
          response,
          request.reply_protocol,
          config.model,
          %{generation_options: config.generation_options}
        )

      {:error, _reason} ->
        {:error, :provider_unavailable}
    end
  rescue
    _error -> {:error, :provider_unavailable}
  catch
    _kind, _reason -> {:error, :provider_unavailable}
  end

  @impl true
  def stream(%Config{} = config, request, emit) when is_function(emit, 1) do
    {model, context, options} = prepare_request(config, request)

    case Elixir.ReqLLM.stream_text(model, context, options) do
      {:ok, %StreamResponse{} = response} ->
        consume_stream(
          response,
          emit,
          request.reply_protocol,
          {config.model, %{generation_options: config.generation_options}}
        )

      {:error, _reason} ->
        {:error, :provider_unavailable}
    end
  rescue
    _error -> {:error, :provider_unavailable}
  catch
    _kind, _reason -> {:error, :provider_unavailable}
  end

  @doc false
  @spec consume_stream(StreamResponse.t(), (String.t() -> :ok | {:error, atom()})) ::
          {:ok, Vxpipe.AgentRuntime.ModelResponse.t()} | {:error, atom()}
  def consume_stream(
        %StreamResponse{} = stream_response,
        emit,
        protocol \\ :mode_message_v1,
        replay_source \\ nil
      )
      when is_function(emit, 1) do
    stream = native_tool_stream(stream_response)

    case StreamResponse.process_stream(stream, on_result: &emit_chunk(&1, emit)) do
      {:ok, %Response{} = response} ->
        {model, context} = replay_source || {stream_response.model, %{}}
        ResponseNormalizer.normalize(response, protocol, model, context)

      {:error, _reason} ->
        {:error, :provider_unavailable}
    end
  rescue
    _error -> {:error, :provider_unavailable}
  catch
    {:vxpipe_emit_failed, _reason} -> {:error, :event_unavailable}
    _kind, _reason -> {:error, :provider_unavailable}
  after
    close_stream(stream_response)
  end

  # ReqLLM 1.31 adds an untagged structured_output chunk after Google JSON text.
  # Its Google decoder gives every native functionCall an :id, including calls
  # without a wire ID. Filter before the SDK derives tool calls and finish reason.
  defp native_tool_stream(%StreamResponse{model: %LLMDB.Model{provider: :google}} = response) do
    chunks =
      Stream.reject(response.stream, fn
        %StreamChunk{type: :tool_call, name: "structured_output", metadata: meta}
        when meta == %{} ->
          true

        _chunk ->
          false
      end)

    %{response | stream: chunks}
  end

  defp native_tool_stream(response), do: response

  defp emit_chunk(text, emit) do
    case emit.(text) do
      :ok -> :ok
      {:error, reason} -> throw({:vxpipe_emit_failed, reason})
    end
  end

  defp close_stream(stream_response) do
    StreamResponse.close(stream_response)
  rescue
    _error -> :ok
  catch
    _kind, _reason -> :ok
  end
end
