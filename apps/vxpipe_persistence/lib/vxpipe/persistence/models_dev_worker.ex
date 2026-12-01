defmodule Vxpipe.Persistence.ModelsDevWorker do
  @moduledoc "Refreshes supported models.dev providers together from one conditional request."
  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 4,
    unique: [period: :infinity, states: :incomplete]

  alias Vxpipe.AgentRuntime.{ModelCatalog, ModelCatalogRecord}
  alias Vxpipe.Persistence.{ProviderCatalogStore, Repo}

  @sources ~w(google openai zenmux mistral deepseek openrouter fireworks-ai)

  @validator __MODULE__.Validator

  def validator_child_spec do
    %{id: @validator, start: {Agent, :start_link, [fn -> nil end, [name: @validator]]}}
  end

  def enqueue_missing do
    if refresh_needed?(Repo), do: Oban.insert!(Vxpipe.Persistence.Jobs, new(%{}))
    :ok
  end

  def refresh_needed?(repo), do: Enum.any?(@sources, &(read(repo, &1) == :miss))

  @impl true
  def perform(_job),
    do:
      refresh(Repo, &Req.get(url: "https://models.dev/api.json", headers: &1, decode_body: false))

  def refresh(repo, request) do
    rows = Enum.map(@sources, &read(repo, &1))

    digests =
      Enum.map(rows, fn
        {:ok, row} -> row.digest
        :miss -> nil
      end)

    headers = conditional_headers(digests)

    case request.(headers) do
      {:ok, %{status: 304}} when headers != [] ->
        store(repo, Enum.map(rows, fn {:ok, row} -> row.value end))

      {:ok, %{status: 200, body: body} = response} ->
        with {:ok, catalog} <- Jason.decode(body),
             {:ok, values} <- normalize(catalog),
             :ok <- store(repo, values) do
          tag = List.first(Req.Response.get_header(response, "etag"))
          digests = Enum.map(values, &:crypto.hash(:sha256, &1))
          Agent.update(@validator, fn _ -> {digests, tag} end)
        else
          _ -> {:error, :invalid_catalog}
        end

      _ ->
        {:error, :catalog_unavailable}
    end
  end

  defp conditional_headers(digests) do
    case Agent.get(@validator, & &1) do
      {^digests, tag} when is_binary(tag) -> [{"if-none-match", tag}]
      _ -> []
    end
  end

  defp normalize(catalog) when is_map(catalog) do
    if Enum.all?(@sources, &match?(%{"models" => models} when is_map(models), catalog[&1])) do
      {:ok, Enum.map(@sources, &provider_value(&1, catalog[&1]["models"]))}
    else
      {:error, :invalid_catalog}
    end
  end

  defp normalize(_), do: {:error, :invalid_catalog}

  defp provider_value(source, models) do
    provider = ModelCatalog.native_provider!(provider_name(source))

    records =
      for {_id, raw} <- models,
          record = normalize_record(raw),
          {:ok, _} <- [ModelCatalogRecord.model(record, provider)],
          do: record

    Jason.encode!(%{models: Enum.sort_by(records, & &1["id"])})
  end

  defp normalize_record(model) when is_map(model) do
    limits = Map.get(model, "limit", %{})

    if is_map(limits) do
      %{
        "id" => model["id"],
        "name" => model["name"],
        "limits" => Map.take(limits, ["context", "output"]),
        "modalities" => normalized_modalities(model["modalities"]),
        "tool_call" => model["tool_call"] == true,
        "reasoning" => model["reasoning"] == true
      }
    end
  end

  defp normalize_record(_), do: nil
  defp normalized_modalities(value) when is_map(value), do: Map.take(value, ["input", "output"])
  defp normalized_modalities(_), do: nil

  defp store(repo, values) do
    now = DateTime.utc_now()

    {:ok, :ok} =
      repo.transaction(fn ->
        Enum.each(Enum.zip(@sources, values), fn {source, value} ->
          :ok = ProviderCatalogStore.put(repo, key(source), 1, value, now)
        end)
      end)

    :ok
  end

  defp read(repo, source), do: ProviderCatalogStore.fetch(repo, key(source), 1)
  defp provider_name("fireworks-ai"), do: "fireworks"
  defp provider_name(source), do: source
  defp key(source), do: "llm_models:" <> provider_name(source)
end
