defmodule Vxpipe.AgentRuntime.ModelCatalog do
  @moduledoc "Locally runnable tool-calling text models from the provider catalog with a bundled snapshot fallback."

  alias Vxpipe.AgentRuntime.{
    ModelOverrides,
    ModelDecodeCache,
    ProviderCatalogRepository,
    ProviderSelection
  }

  @providers %{
    "google" => {:google, "gemini-2.5-flash"},
    "openai" => {:openai, "gpt-5"},
    "zenmux" => {:zenmux, "openai/gpt-5"},
    "mistral" => {:mistral, "mistral-small-latest"},
    "deepseek" => {:deepseek, "deepseek-flash"},
    "openrouter" => {:openrouter, "google/gemini-3.5-flash-lite"},
    "fireworks" => {:fireworks_ai, "accounts/fireworks/models/nemotron-lightning-3p5-30b-a3b"}
  }

  def repository, do: Application.get_env(:vxpipe_agent_runtime, :provider_catalog_repository)

  def native_provider!(provider), do: @providers |> Map.fetch!(provider) |> elem(0)

  def models(provider, repository \\ repository()) do
    case Map.fetch(@providers, provider) do
      {:ok, {native, default}} -> {:ok, list(provider, native, default, repository)}
      :error -> {:error, :unsupported_provider}
    end
  end

  def resolve(provider, id, repository \\ repository()) do
    with {:ok, {native, _default}} <- Map.fetch(@providers, provider) do
      key = "llm_models:" <> provider

      case ProviderCatalogRepository.fetch(repository, key, 1) do
        :miss -> bundled(native, id)
        {:ok, row} -> find_record(ModelDecodeCache.records(key, row, native), id)
      end
    else
      :error -> {:error, :unsupported_provider}
    end
  end

  # Hosts may still pass the older string option. Resolve it through the same catalog
  # as an editor selection, and hand ReqLLM a record for the lifetime of the call.
  def configured_model(%LLMDB.Model{} = model), do: {:ok, model}

  def configured_model(spec) when is_binary(spec) do
    with {:ok, {native, id}} <- LLMDB.parse(spec), do: resolve_native(native, id)
  end

  def configured_model(_), do: {:error, :invalid_model}

  def resolve_native(native, id) do
    case Enum.find(@providers, fn {_public, {provider, _}} -> provider == native end) do
      {public, _} -> resolve(public, id)
      nil -> ReqLLM.model({native, id, []})
    end
  end

  defp bundled(native, id) do
    case find_record(ModelOverrides.models(native), id) do
      {:ok, model} ->
        {:ok, model}

      _ ->
        case LLMDB.model({native, id}) do
          {:ok, model} -> {:ok, model}
          _ -> {:error, :model_not_found}
        end
    end
  end

  defp find_record(records, id) do
    case Enum.find(records, &(&1.id == id)) do
      nil -> {:error, :model_not_found}
      model -> {:ok, ModelOverrides.execution_hints(model)}
    end
  end

  defp list(provider, native, default, repository) do
    records(provider, native, repository)
    |> Map.new(&{&1.id, &1})
    |> Map.values()
    |> Enum.filter(&chat_model?/1)
    |> Enum.filter(
      &match?(
        {:ok, _},
        ProviderSelection.translate(provider, ModelOverrides.execution_hints(&1), %{}, %{})
      )
    )
    |> Enum.map(fn model ->
      %{
        id: model.id,
        name: display_name(provider, model),
        default: model.id == default,
        voices: nil,
        tool_support: true,
        context_limit: Map.get(model.limits || %{}, :context)
      }
    end)
    |> Enum.sort_by(&{not &1.default, &1.name, &1.id})
  end

  defp records(provider, native, repository) do
    key = "llm_models:" <> provider

    case ProviderCatalogRepository.fetch(repository, key, 1) do
      :miss -> LLMDB.models(native) ++ ModelOverrides.models(native)
      {:ok, row} -> ModelDecodeCache.records(key, row, native)
    end
  end

  defp display_name("mistral", %{id: "mistral-small-latest"}), do: "Mistral Small (latest alias)"
  defp display_name(_provider, model), do: model.name || model.id

  defp chat_model?(model) do
    output = Map.get(model.modalities || %{}, :output) || []

    :text in output and :image not in output and :video not in output and
      get_in(model.capabilities || %{}, [:tools, :enabled]) == true
  end
end
