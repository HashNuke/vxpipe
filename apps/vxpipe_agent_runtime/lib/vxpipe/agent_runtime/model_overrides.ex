defmodule Vxpipe.AgentRuntime.ModelOverrides do
  @moduledoc "Runtime model declarations and execution hints for the bundled LLMDB snapshot."

  @overrides %{
    deepseek: [
      %{
        provider: :deepseek,
        id: "deepseek-flash",
        name: "DeepSeek V4.1 Flash",
        limits: %{context: 1_048_576, output: 393_216},
        modalities: %{input: [:text], output: [:text]},
        capabilities: %{
          tools: %{enabled: true, streaming: true},
          streaming: %{text: true, tool_calls: true}
        }
      }
    ],
    fireworks_ai: [
      %{
        provider: :fireworks_ai,
        id: "accounts/fireworks/models/nemotron-lightning-3p5-30b-a3b",
        name: "Nemotron 3.5 Lightning 30B A3B",
        limits: %{context: 262_144, output: 262_144},
        modalities: %{input: [:text], output: [:text]},
        capabilities: %{
          reasoning: %{enabled: true},
          streaming: %{tool_calls: true},
          tools: %{enabled: true}
        },
        cost: %{input: 0.05, output: 0.2, cache_read: 0.01},
        extra: %{
          "reasoning_options" => [%{"type" => "toggle"}],
          "structured_output" => true,
          "temperature" => true
        }
      }
    ],
    openai: [
      %{
        provider: :openai,
        id: "gpt-6-luna",
        name: "GPT-6 Luna",
        modalities: %{input: [:text], output: [:text]},
        capabilities: %{tools: %{enabled: true}},
        extra: %{
          "constraints" => %{"token_limit_key" => "max_output_tokens"},
          "wire" => %{"protocol" => "openai_responses"}
        }
      }
    ]
  }

  def models(provider) do
    Enum.map(Map.get(@overrides, provider, []), fn spec ->
      {:ok, model} = ReqLLM.model(spec)
      model
    end)
  end

  defdelegate resolve(provider, id), to: Vxpipe.AgentRuntime.ModelCatalog, as: :resolve_native

  @doc "Restores execution options omitted by models.dev before caching a decoded record."
  def catalog_execution_hints(%LLMDB.Model{id: id, provider: provider} = model) do
    hints =
      case LLMDB.model({provider, id}) do
        {:ok, %{id: ^id} = bundled} ->
          Map.take(bundled.extra || %{}, ~w(constraints wire reasoning_options temperature))

        _ ->
          %{}
      end

    extra = Map.merge(model.extra || %{}, hints)
    %{model | extra: token_constraint(model, extra)}
  end

  # ReqLLM's OpenAI reasoning profile renames max_tokens. Supply the completion
  # key up front for strict validation when the bundled metadata has no key.
  defp token_constraint(%{provider: :openai, capabilities: %{reasoning: %{enabled: true}}}, extra) do
    Map.update(
      extra,
      "constraints",
      %{"token_limit_key" => "max_completion_tokens"},
      fn constraints ->
        Map.put_new(constraints, "token_limit_key", "max_completion_tokens")
      end
    )
  end

  defp token_constraint(_model, extra), do: extra

  def execution_hints(model) do
    override = Enum.find(Map.get(@overrides, model.provider, []), &(&1.id == model.id))

    case override do
      %{extra: extra} -> %{model | extra: Map.merge(model.extra || %{}, extra)}
      _ -> model
    end
  end
end
