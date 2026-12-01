defmodule Vxpipe.Calls.CachedVoices do
  @moduledoc "Serves cached authoring data after the caller has authorized the provider binding."
  alias Vxpipe.AgentRuntime.ProviderCatalogRepository
  alias Vxpipe.CallEngine.VoiceCatalog
  alias Vxpipe.CallEngine.VoiceCatalog.Query

  def request(repo, scope, key, identity, operation, query, enqueue, fallback) do
    row = ProviderCatalogRepository.fetch(repo, key, 1, identity)

    age =
      case row do
        {:ok, row} -> DateTime.diff(DateTime.utc_now(), row.checked_at)
        :miss -> :infinity
      end

    cond do
      operation == :refresh and age < 60 ->
        {:ok, %{status: "fresh"}}

      operation == :refresh ->
        with :ok <- enqueue.(key), do: {:ok, %{status: "queued"}}

      true ->
        if age >= 86_400, do: enqueue.(key)
        serve(row, scope, operation, query, fallback)
    end
  end

  defp serve(:miss, _, :describe, _, fallback), do: descriptor(fallback, "miss")

  defp serve(:miss, %{provider: provider}, {:get, id}, _, live)
       when provider in ~w(inworld mistral soniox) do
    with {:ok, page} <- live.(:list, %{}), do: {:ok, Enum.find(page.voices, &(&1.id == id))}
  end

  defp serve(:miss, _, op, query, live), do: live.(op, query)
  defp serve({:ok, %{value: "null"}}, _, :describe, _, fallback), do: descriptor(fallback, "live")
  defp serve({:ok, %{value: "null"}}, _, op, query, live), do: live.(op, query)

  defp serve({:ok, row}, scope, :list, %{"cursor" => "cache:" <> offset} = query, _),
    do: serve_cached(row, scope, :list, Map.put(query, "cursor", offset))

  defp serve({:ok, _}, _, :list, %{"cursor" => cursor} = query, live) when is_binary(cursor),
    do: live.(:list, query)

  defp serve({:ok, row}, scope, op, query, _), do: serve_cached(row, scope, op, query)

  defp serve_cached(row, scope, operation, query) do
    voices =
      Jason.decode!(row.value, keys: :atoms!)
      |> Enum.filter(&compatible?(&1, scope))
      |> Enum.map(&Map.delete(&1, :models))

    case operation do
      :describe ->
        {:ok, Map.merge(description(scope, voices), %{cached: true, freshness: freshness(row)})}

      {:get, "brian"}
      when scope.provider == "elevenlabs" and scope.capability == "speech_to_speech" ->
        {:ok, %{id: "brian", name: "Brian", attributes: []}}

      {:get, id} ->
        {:ok, Enum.find(voices, &(&1.id == id))}

      :list ->
        with {:ok, parsed} <- Query.parse(query, description(scope, voices).filters),
             {:ok, page} <- Query.page(voices, parsed) do
          {:ok, %{page | nextCursor: page.nextCursor && "cache:" <> page.nextCursor}}
        end
    end
  end

  defp description(scope, voices) do
    {:ok, descriptor} = VoiceCatalog.describe(scope)
    derive_filters(descriptor, voices)
  end

  defp derive_filters(description, voices) do
    filters =
      Enum.map(description.filters, fn
        %{type: "text", key: key} = filter when key in ~w(country accent style use_case) ->
          values =
            for voice <- voices,
                attr <- voice.attributes,
                attr.key == key,
                value <- String.split(attr.value, ", "),
                do: value

          options = values |> Enum.uniq() |> Enum.sort() |> Enum.map(&%{value: &1, label: &1})
          Map.merge(filter, %{type: "select", options: options})

        filter ->
          filter
      end)

    %{description | filters: filters}
  end

  defp compatible?(%{models: models}, scope),
    do: scope.capability == "speech_to_speech" or scope.model in models

  defp compatible?(_, _), do: true

  defp freshness(row),
    do:
      if(DateTime.diff(DateTime.utc_now(), row.checked_at) >= 86_400, do: "stale", else: "fresh")

  defp descriptor(fallback, state) do
    with {:ok, descriptor} <- fallback.(:describe, %{}),
         do: {:ok, Map.merge(derive_filters(descriptor, []), %{cached: true, freshness: state})}
  end
end
