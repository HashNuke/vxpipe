defmodule Vxpipe.AgentRuntime.Provider.ReqLLM.ResponseNormalizer do
  @moduledoc false

  alias Elixir.ReqLLM.Response
  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
  alias Vxpipe.AgentRuntime.Provider.ReqLLM.Replay

  @spec normalize(Response.t(), :conversation_summary | :mode_message_v1) ::
          {:ok, ModelResponse.t()} | {:error, atom()}
  def normalize(
        %Response{} = response,
        protocol \\ :mode_message_v1,
        model \\ nil,
        replay_context \\ %{}
      ) do
    classified = Response.classify(response)

    with :ok <- validate_completion(response, classified, protocol, model),
         {:ok, calls} <- normalize_tool_calls(classified.tool_calls),
         {:ok, replay} <-
           capture_replay(protocol, model, response, classified.text, calls, replay_context) do
      metadata = call_metadata(response, model)
      usage = Map.get(metadata, :usage) || %{}

      ModelResponse.new(
        text: classified.text,
        tool_calls: calls,
        usage: response_usage(usage, model),
        provider_metadata: Map.delete(metadata, :usage),
        provider_replay: replay
      )
    else
      _invalid -> {:error, :invalid_provider_response}
    end
  rescue
    _error -> {:error, :invalid_provider_response}
  catch
    _kind, _reason -> {:error, :invalid_provider_response}
  end

  defp call_metadata(response, %LLMDB.Model{} = model) do
    response |> Response.call_metadata() |> Map.put(:model, model.provider_model_id || model.id)
  end

  defp call_metadata(response, _model), do: Response.call_metadata(response)

  # ReqLLM also converts buffered Google replies through its Chat Completions decoder.
  defp response_usage(usage, %LLMDB.Model{provider: provider})
       when provider in [:deepseek, :fireworks_ai, :google, :mistral, :openrouter, :zenmux],
       do: chat_usage(usage)

  defp response_usage(usage, %LLMDB.Model{provider: :openai} = model) do
    case Elixir.ReqLLM.RequestPlan.openai_surface(model) do
      {:ok, :openai_chat_completions, _, _} -> chat_usage(usage)
      _ -> usage
    end
  end

  defp response_usage(usage, _model), do: usage

  defp chat_usage(usage) do
    facts =
      usage
      |> Elixir.ReqLLM.Usage.normalize()
      |> Map.take([:usage_reported, :billing_usage_complete])

    Map.merge(usage, facts)
  end

  defp capture_replay(:mode_message_v1, model, response, text, calls, context),
    do: Replay.capture(model, response, text, calls, context)

  defp capture_replay(_protocol, _model, _response, _text, _calls, _context), do: {:ok, %{}}

  defp validate_completion(response, classified, :conversation_summary, %LLMDB.Model{
         provider: :openai,
         id: "openai/gpt-5"
       }),
       do: validate_completion(response, classified, :mode_message_v1, nil)

  defp validate_completion(_response, _classified, :conversation_summary, _model), do: :ok

  defp validate_completion(response, classified, :mode_message_v1, _model) do
    complete? =
      classified.finish_reason == :stop or
        (classified.finish_reason == :tool_calls and classified.tool_calls != [])

    if complete? and is_nil(response.error) and Response.refusals(response) == [],
      do: :ok,
      else: {:error, :invalid_provider_response}
  end

  defp normalize_tool_calls(calls) when is_list(calls) do
    calls
    |> Enum.reject(&provider_owned_call?/1)
    |> Enum.reduce_while({:ok, []}, fn call, {:ok, normalized} ->
      case normalize_tool_call(call) do
        {:ok, call} -> {:cont, {:ok, [call | normalized]}}
        {:error, _reason} -> {:halt, {:error, :invalid_provider_response}}
      end
    end)
    |> case do
      {:ok, normalized} -> {:ok, Enum.reverse(normalized)}
      {:error, _reason} = error -> error
    end
  end

  defp normalize_tool_calls(_calls), do: {:error, :invalid_provider_response}

  defp normalize_tool_call(call) when is_map(call) do
    ToolCall.new(
      id: fetch(call, :id),
      name: fetch(call, :name),
      arguments: fetch(call, :arguments),
      provider_metadata: Elixir.ReqLLM.ToolCall.metadata(call)
    )
  end

  defp normalize_tool_call(_call), do: {:error, :invalid_provider_response}

  defp provider_owned_call?(call) do
    Elixir.ReqLLM.ToolCall.flagged_builtin?(call) or
      Elixir.ReqLLM.ToolCall.provider_native?(call)
  end

  defp fetch(map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
end
