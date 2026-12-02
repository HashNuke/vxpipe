defmodule Vxpipe.AgentRuntime.Provider.ReqLLM.RouterReplay do
  @moduledoc false

  alias Elixir.ReqLLM.Message.{ContentPart, ReasoningDetails}
  alias Vxpipe.AgentRuntime.{Message, ProviderReplay}

  @keys ~w(format provider model wire_model source_digest options_digest reasoning details)

  def native_tools(options, %{provider: provider}, :mode_message_v1)
      when provider in [:openrouter, :zenmux] do
    Keyword.update(
      options,
      :provider_options,
      [vxpipe_native_tool_calls_only: true],
      &Keyword.put(&1, :vxpipe_native_tool_calls_only, true)
    )
  end

  def native_tools(options, _model, _protocol), do: options

  def capture(model, response, text, calls, context) do
    message = response.message

    reasoning =
      message.content |> Enum.filter(&(&1.type == :thinking)) |> Enum.map_join("", & &1.text)

    with true <- Enum.all?(message.content, &valid_part?/1),
         {:ok, details} <- details(message.reasoning_details, model.provider, reasoning) do
      if reasoning == "" and details == [] do
        {:ok, %{}}
      else
        # ReqLLM omits raw ZenMux buffered details and replays typed stream details.
        retained =
          case {model.provider, message.reasoning_details} do
            {:zenmux, [%{} = first | _]} when not is_struct(first) -> []
            _ -> details
          end

        capture_private(model, text, calls, context, reasoning, retained)
      end
    else
      _invalid -> {:error, :invalid_provider_replay}
    end
  end

  def restore(projected, %Message{} = source, model, options) do
    # Older saved histories also contain the router-reported identifier.
    replay = source.provider_replay

    with true <- model.provider in [:openrouter, :zenmux],
         :ok <- ProviderReplay.validate(replay),
         true <- Enum.sort(Map.keys(Map.delete(replay, "response_model"))) == Enum.sort(@keys),
         true <- replay["format"] == "router_chat_v1",
         true <- replay["provider"] == Atom.to_string(model.provider),
         true <- replay["model"] == model.id,
         true <- replay["wire_model"] == (model.provider_model_id || model.id),
         true <- replay["source_digest"] == digest_source(source.content, source.tool_calls),
         true <- replay["options_digest"] == digest(options),
         reasoning when is_binary(reasoning) <- replay["reasoning"],
         details when is_list(details) <- replay["details"],
         true <- Enum.all?(details, &valid_detail?/1) do
      content =
        if reasoning == "",
          do: projected.content,
          else: [ContentPart.thinking(reasoning) | projected.content]

      %{projected | content: content, reasoning_details: restore_details(details, model.provider)}
    else
      _invalid -> raise ArgumentError, "invalid or incompatible provider replay"
    end
  end

  defp capture_private(model, text, calls, context, reasoning, details) do
    replay = %{
      "format" => "router_chat_v1",
      "provider" => Atom.to_string(model.provider),
      "model" => model.id,
      "wire_model" => model.provider_model_id || model.id,
      "source_digest" => digest_source(text, calls),
      "options_digest" => digest(Map.get(context, :generation_options, [])),
      "reasoning" => reasoning,
      "details" => details
    }

    with :ok <- ProviderReplay.validate(replay), do: {:ok, replay}
  end

  defp details(value, _provider, _reasoning) when value in [nil, []], do: {:ok, []}

  defp details(value, provider, reasoning) when is_list(value) do
    if equivalent_thinking?(value, provider, reasoning) do
      {:ok, []}
    else
      wire = Enum.map(value, &wire_detail(&1, provider))

      if Enum.all?(wire, &valid_detail?/1),
        do: {:ok, wire},
        else: {:error, :invalid_provider_replay}
    end
  end

  defp details(_value, _provider, _reasoning), do: {:error, :invalid_provider_replay}

  defp restore_details(details, :zenmux) do
    details
    |> Enum.with_index()
    |> Enum.map(fn {detail, index} ->
      ReasoningDetails.from_openai_compatible(detail, :zenmux, index)
    end)
  end

  defp restore_details(details, :openrouter), do: details

  defp wire_detail(%ReasoningDetails{provider: provider} = detail, provider),
    do: ReasoningDetails.to_openai_compatible(detail)

  defp wire_detail(detail, _provider), do: detail

  defp equivalent_thinking?(details, provider, reasoning) do
    valid? =
      details
      |> Enum.with_index()
      |> Enum.all?(fn
        {%ReasoningDetails{
           provider: ^provider,
           format: "openai-reasoning-content-v1",
           index: index,
           text: text,
           signature: nil,
           provider_data: nil,
           encrypted?: false
         }, index} ->
          is_binary(text)

        _invalid ->
          false
      end)

    valid? and Enum.map_join(details, "", & &1.text) == reasoning
  end

  defp valid_part?(%ContentPart{type: type, text: text, metadata: metadata})
       when type in [:text, :thinking],
       do: is_binary(text) and metadata == %{}

  defp valid_part?(_part), do: false

  defp valid_detail?(%{"type" => type} = value) when is_binary(type) and type != "",
    do:
      not is_struct(value) and ProviderReplay.validate(value) == :ok and
        valid_fields?(type, value)

  defp valid_detail?(_value), do: false

  defp valid_fields?(type, value) do
    common? =
      Enum.all?(~w(id format signature text), &(is_nil(value[&1]) or is_binary(value[&1])))

    index? = is_nil(value["index"]) or (is_integer(value["index"]) and value["index"] >= 0)
    encrypted? = is_nil(value["signature_encrypted"]) or is_boolean(value["signature_encrypted"])

    payload? =
      case type do
        "reasoning.text" -> true
        "reasoning.summary" -> is_binary(value["summary"])
        "reasoning.encrypted" -> is_binary(value["data"])
        _unknown -> false
      end

    common? and index? and encrypted? and payload?
  end

  defp digest_source(text, calls),
    do: digest({text, Enum.map(calls, &{&1.id, &1.name, &1.arguments, &1.provider_metadata})})

  defp digest(value),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
      |> Base.encode16(case: :lower)
end
