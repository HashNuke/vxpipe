defmodule Vxpipe.Providers.Mistral.Voices do
  @moduledoc "Searches the authorized account's Voxtral 3 preset catalog by synthesis slug."
  alias Vxpipe.CallEngine.VoiceCatalog.{HTTP, Query}
  alias Vxpipe.Providers.Mistral.TTS

  def catalog_policy, do: {:cached, :credential}

  def filters,
    do: [
      %{key: "language", label: "Language", type: "language"},
      %{
        key: "gender",
        label: "Gender",
        type: "select",
        options: Enum.map(~w(female male neutral), &%{value: &1, label: String.capitalize(&1)})
      }
    ]

  def list(scope, query, %{"api_key" => key}, options) do
    params =
      %{
        "type" => "preset",
        "page_size" => Query.page_size(),
        "query" => String.trim(query.search),
        "page_token" => query.cursor
      }
      |> Map.merge(
        Map.new(query.filters, fn {k, v} -> {k, v |> String.trim() |> String.downcase()} end)
      )
      |> Map.reject(fn {_k, v} -> v in ["", nil] end)

    with {:ok, %{"data" => rows} = body} when is_list(rows) and length(rows) <= 50 <-
           HTTP.get(
             "https://api.mistral.ai/v2/audio/voices",
             [{"authorization", "Bearer " <> key}],
             params,
             options
           ),
         cursor = body["next_page_token"],
         true <- is_nil(cursor) or (Query.text?(cursor, 2048) and cursor != ""),
         {:ok, voices} <- entries(rows, scope.model) do
      {:ok, %{voices: voices, nextCursor: cursor}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_voice_catalog_response}
    end
  end

  def get(scope, id, payload, options) do
    case TTS.public_options(model: scope.model, voice: id) do
      {:ok, _} -> find(scope, id, payload, options, nil, MapSet.new())
      _ -> {:ok, nil}
    end
  end

  # Search matches names. Hydration must match the exact preset slug across pages.
  defp find(scope, id, payload, options, cursor, visited) do
    with {:ok, page} <- list(scope, %{search: "", filters: %{}, cursor: cursor}, payload, options) do
      case Enum.find(page.voices, &(&1.id == id)) do
        nil when is_nil(page.nextCursor) ->
          {:ok, nil}

        nil ->
          if MapSet.member?(visited, page.nextCursor) or MapSet.size(visited) >= 19,
            do: {:error, :invalid_voice_catalog_response},
            else:
              find(
                scope,
                id,
                payload,
                options,
                page.nextCursor,
                MapSet.put(visited, page.nextCursor)
              )

        entry ->
          {:ok, entry}
      end
    end
  end

  defp entries(rows, model) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, acc} ->
      case entry(row, model) do
        :skip -> {:cont, {:ok, acc}}
        {:ok, voice} -> {:cont, {:ok, [voice | acc]}}
        :error -> {:halt, {:error, :invalid_voice_catalog_response}}
      end
    end)
    |> case do
      {:ok, voices} -> {:ok, Enum.reverse(voices)}
      error -> error
    end
  end

  defp entry(%{"type" => "custom"}, _), do: :skip

  defp entry(%{"type" => "preset", "slug" => id, "name" => name} = row, model) do
    case TTS.public_options(model: model, voice: id) do
      {:ok, _} -> project(id, name, row)
      _ -> :skip
    end
  end

  defp entry(_, _), do: :error

  defp project(id, name, row) do
    languages = row["languages"] || []

    with true <- Query.text?(name, 256) and String.trim(name) != "",
         true <-
           is_list(languages) and length(languages) <= 64 and
             Enum.all?(languages, &Query.text?(&1, 64)) do
      locale = Enum.map_join(languages, ", ", &locale/1)

      attrs =
        for {key, value} <- [{"language", locale}, {"gender", row["gender"]}],
            Query.text?(value, 256) and value != "",
            do: %{key: key, label: String.capitalize(key), value: value}

      {:ok, %{id: id, name: name, attributes: attrs}}
    else
      _ -> :error
    end
  end

  defp locale(value) do
    case String.split(value, ["-", "_"], parts: 2) do
      [base, country] -> String.downcase(base) <> "-" <> String.upcase(country)
      [base] -> String.downcase(base)
    end
  end
end
