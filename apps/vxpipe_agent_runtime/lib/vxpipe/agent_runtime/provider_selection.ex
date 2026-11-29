defmodule Vxpipe.AgentRuntime.ProviderSelection do
  @moduledoc "Validates public model selections and translates them to internal provider options."

  @google_endpoint "https://generativelanguage.googleapis.com/v1beta"
  @zenmux_endpoint "https://zenmux.ai/api/v1"
  @common [:temperature, :top_p, :top_k, :max_tokens, :seed, :stop]
  @google [:google_thinking_budget, :google_thinking_level]

  def translate("openai", model, common, specific) when is_binary(model) do
    with true <- local_model?(model),
         {:ok, common} <- options(common, @common),
         true <- Enum.all?(common, &valid_common?/1),
         {:ok, []} <- options(specific, []),
         {:ok, resolved} <- openai_model(model),
         true <- resolved.provider == :openai,
         generation <- openai_generation_options(common, resolved),
         {:ok, provider} <- ReqLLM.provider(:openai),
         {:ok, _validated} <-
           ReqLLM.Provider.Options.process(
             provider,
             :chat,
             resolved,
             Keyword.put(generation, :on_unsupported, :error)
           ) do
      {:ok,
       [
         model: openai_model_spec(model, resolved),
         generation_options: generation,
         streaming: true
       ]}
    else
      _invalid -> {:error, :invalid_provider_selection}
    end
  rescue
    _exception -> {:error, :invalid_provider_selection}
  end

  @spec translate(String.t(), String.t(), map(), map()) ::
          {:ok, keyword()} | {:error, :invalid_provider_selection}
  def translate("google", model, common, specific) when is_binary(model) do
    with true <- local_model?(model),
         {:ok, common} <- options(common, @common),
         true <- Enum.all?(common, &valid_common?/1),
         {:ok, specific} <- options(specific, @google),
         true <- valid_google?(specific),
         {:ok, resolved} <- ReqLLM.model("google:" <> model),
         true <- resolved.provider == :google,
         generation <-
           common ++
             [
               base_url: @google_endpoint,
               provider_options: Keyword.put(specific, :google_auth_header, true)
             ],
         {:ok, provider} <- ReqLLM.provider(:google),
         {:ok, _validated} <-
           ReqLLM.Provider.Options.process(
             provider,
             :chat,
             resolved,
             Keyword.put(generation, :on_unsupported, :error)
           ) do
      {:ok, [model: "google:" <> model, generation_options: generation, streaming: true]}
    else
      _invalid -> {:error, :invalid_provider_selection}
    end
  rescue
    _exception -> {:error, :invalid_provider_selection}
  end

  def translate("zenmux", model, common, specific) when is_binary(model) do
    with true <- local_model?(model),
         {:ok, common} <- options(common, @common),
         true <- Enum.all?(common, &valid_common?/1),
         {:ok, specific} <- options(specific, [:provider]),
         true <- Enum.all?(specific, fn {:provider, value} -> valid_native_routing?(value) end),
         specific <- native_options(specific),
         {:ok, resolved} <- ReqLLM.model("zenmux:" <> model),
         true <- resolved.provider == :zenmux,
         generation <- common ++ [base_url: @zenmux_endpoint, provider_options: specific],
         {:ok, provider} <- ReqLLM.provider(:zenmux),
         {:ok, _validated} <-
           ReqLLM.Provider.Options.process(
             provider,
             :chat,
             resolved,
             Keyword.put(generation, :on_unsupported, :error)
           ) do
      {:ok, [model: "zenmux:" <> model, generation_options: generation, streaming: true]}
    else
      _invalid -> {:error, :invalid_provider_selection}
    end
  rescue
    _exception -> {:error, :invalid_provider_selection}
  end

  def translate("sarvam", "sarvam-105b" = id, common, specific) do
    with {:ok, common} <- options(common, [:max_tokens]),
         true <- Enum.all?(common, &valid_common?/1),
         {:ok, []} <- options(specific, []),
         {:ok, model} <- direct_model(:sarvam, id) do
      generation = [
        base_url: "https://api.sarvam.ai/v2",
        max_retries: 0,
        max_tokens: Keyword.get(common, :max_tokens, 4096)
      ]

      {:ok, [model: model, generation_options: generation, streaming: true]}
    else
      _invalid -> {:error, :invalid_provider_selection}
    end
  end

  def translate("inworld", "openai/gpt-5" = id, common, specific) do
    with {:ok, common} <- options(common, [:max_tokens]),
         true <- Enum.all?(common, &valid_common?/1),
         {:ok, []} <- options(specific, []),
         {:ok, model} <- direct_model(:inworld, id) do
      generation = [
        base_url: "https://api.inworld.ai/v1",
        max_completion_tokens: Keyword.get(common, :max_tokens, 4096)
      ]

      {:ok, [model: model, generation_options: generation, streaming: true]}
    else
      _invalid -> {:error, :invalid_provider_selection}
    end
  end

  def translate(provider, model, common, specific)
      when provider in ["deepseek", "openrouter", "fireworks", "mistral"] and is_binary(model) do
    {native, endpoint} = direct_provider(provider)

    with true <- local_model?(model),
         {:ok, common} <- options(common, @common),
         true <- Enum.all?(common, &valid_common?/1),
         {:ok, specific} <- direct_options(provider, specific),
         {:ok, resolved} <- direct_model(native, model),
         true <- resolved.provider == native,
         generation =
           Keyword.put_new(common, :max_tokens, 4096) ++
             [base_url: endpoint, provider_options: specific],
         {:ok, adapter} <- ReqLLM.provider(native),
         {:ok, _validated} <-
           ReqLLM.Provider.Options.process(
             adapter,
             :chat,
             resolved,
             Keyword.put(generation, :on_unsupported, :error)
           ) do
      {:ok, [model: resolved, generation_options: generation, streaming: true]}
    else
      _invalid -> {:error, :invalid_provider_selection}
    end
  rescue
    _exception -> {:error, :invalid_provider_selection}
  end

  def translate(_provider, _model, _common, _specific),
    do: {:error, :invalid_provider_selection}

  defp direct_provider("mistral"), do: {:mistral, "https://api.mistral.ai/v1"}
  defp direct_provider("deepseek"), do: {:deepseek, "https://api.deepseek.com"}
  defp direct_provider("openrouter"), do: {:openrouter, "https://openrouter.ai/api/v1"}
  defp direct_provider("fireworks"), do: {:fireworks_ai, "https://api.fireworks.ai/inference/v1"}

  defp direct_model(:mistral, id)
       when id in ~w(mistral-small-latest mistral-small-2506 mistral-small-2603),
       do: ReqLLM.model("mistral:" <> id)

  defp direct_model(:mistral, _id), do: {:error, :unsupported_model}

  defp direct_model(provider, model),
    do: Vxpipe.AgentRuntime.ModelOverrides.resolve(provider, model)

  defp direct_options("deepseek", input) do
    with {:ok, options} <- options(input, [:thinking]),
         true <- Enum.all?(options, fn {:thinking, value} -> value in ["enabled", "disabled"] end) do
      {:ok, Enum.map(options, fn {:thinking, value} -> {:thinking, %{type: value}} end)}
    else
      _invalid -> :error
    end
  end

  defp direct_options(_provider, input), do: options(input, [])

  defp local_model?(model) do
    byte_size(model) in 1..256 and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._\/-]*\z/, model)
  end

  defp openai_model(model), do: Vxpipe.AgentRuntime.ModelOverrides.resolve(:openai, model)
  defp openai_model_spec("gpt-6-luna", resolved), do: resolved
  defp openai_model_spec(model, _resolved), do: "openai:" <> model

  defp openai_generation_options(common, resolved) do
    case {get_in(resolved.extra, ["constraints", "token_limit_key"]),
          Keyword.pop(common, :max_tokens)} do
      {"max_output_tokens", {count, rest}} when is_integer(count) ->
        Keyword.put(rest, :max_output_tokens, count)

      {"max_output_tokens", {nil, rest}} ->
        Keyword.put(rest, :max_output_tokens, 4096)

      {"max_completion_tokens", {count, rest}} when is_integer(count) ->
        Keyword.put(rest, :max_completion_tokens, count)

      {"max_completion_tokens", {nil, rest}} ->
        Keyword.put(rest, :max_completion_tokens, 4096)

      {_limit_key, {_count, _rest}} ->
        common
    end
  end

  defp options(%_struct{}, _allowed), do: :error

  defp options(input, allowed) when is_map(input) do
    Enum.reduce_while(input, {:ok, []}, fn {key, value}, {:ok, acc} ->
      case Enum.find(allowed, &(Atom.to_string(&1) == key)) do
        nil -> {:halt, :error}
        key -> {:cont, {:ok, [{key, value} | acc]}}
      end
    end)
  end

  defp options(_input, _allowed), do: :error

  defp valid_common?({:temperature, value}), do: is_number(value) and value >= 0 and value <= 2
  defp valid_common?({:top_p, value}), do: is_number(value) and value > 0 and value <= 1
  defp valid_common?({:top_k, value}), do: is_integer(value) and value in 1..100
  defp valid_common?({:max_tokens, value}), do: is_integer(value) and value in 1..1_048_576
  defp valid_common?({:seed, value}), do: is_integer(value) and value in 0..2_147_483_647

  defp valid_common?({:stop, values}) do
    is_list(values) and length(values) in 1..16 and
      Enum.all?(values, &(is_binary(&1) and String.valid?(&1) and byte_size(&1) in 1..256))
  end

  defp valid_google?(options) do
    not (Keyword.has_key?(options, :google_thinking_budget) and
           Keyword.has_key?(options, :google_thinking_level)) and
      Enum.all?(options, fn
        {:google_thinking_budget, value} -> is_integer(value) and value in 0..65_536
        {:google_thinking_level, value} -> value in ["minimal", "low", "medium", "high"]
      end)
  end

  defp valid_native_routing?(%_struct{}), do: false

  defp valid_native_routing?(input) when is_map(input),
    do: Enum.all?(input, &valid_native_field?/1)

  defp valid_native_routing?(_input), do: false

  defp valid_native_field?({"fallback", value}),
    do: is_boolean(value) or routing_provider?(value)

  defp valid_native_field?({"routing", %_struct{}}), do: false

  defp valid_native_field?({"routing", input}) when is_map(input),
    do: Enum.all?(input, &valid_routing_field?/1)

  defp valid_native_field?(_field), do: false

  defp valid_routing_field?({"type", value}),
    do: value in ["priority", "round_robin", "least_latency"]

  defp valid_routing_field?({"primary_factor", value}), do: value in ["cost", "speed", "quality"]

  defp valid_routing_field?({"providers", values}) when is_list(values),
    do: length(values) in 1..16 and Enum.all?(values, &routing_provider?/1)

  defp valid_routing_field?(_field), do: false

  defp routing_provider?(value),
    do: is_binary(value) and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.-]{0,63}\z/, value)

  defp native_options(specific) do
    Enum.map(specific, fn {:provider, input} ->
      {:ok, fields} = options(input, [:fallback, :routing])
      {:provider, Map.new(fields, &native_field/1)}
    end)
  end

  defp native_field({:routing, input}) do
    {:ok, fields} = options(input, [:type, :primary_factor, :providers])
    {:routing, Map.new(fields)}
  end

  defp native_field(field), do: field
end
