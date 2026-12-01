defmodule Vxpipe.Providers.Inworld.Voices do
  @moduledoc "Workspace voice discovery and authenticated MP3 previews."
  alias Vxpipe.CallEngine.VoiceCatalog.{HTTP, Query}
  @origin "https://api.inworld.ai"

  def catalog_policy, do: {:cached, :credential}

  def filters, do: [%{key: "language", label: "Native language", type: "language"}]

  def list(_scope, query, payload, options) do
    params = %{pageSize: Query.page_size()}
    params = if query.cursor, do: Map.put(params, :pageToken, query.cursor), else: params

    params =
      case Map.get(query.filters, "language") do
        nil -> params
        language -> Map.put(params, :languages, language)
      end

    with {:ok, body} <-
           HTTP.get(@origin <> "/voices/v1/voices", headers(payload), params, options),
         %{"voices" => rows} when is_list(rows) and length(rows) <= 50 <- body,
         {:ok, voices} <- entries(rows),
         cursor = Map.get(body, "nextPageToken"),
         true <- is_nil(cursor) or Query.text?(cursor, 2048) do
      voices = Enum.filter(voices, &Query.matches?(&1, %{query | filters: %{}}))
      {:ok, %{voices: Enum.uniq_by(voices, & &1.id), nextCursor: if(cursor != "", do: cursor)}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_voice_catalog_response}
    end
  end

  def get(scope, id, payload, options), do: find(scope, id, payload, options, nil, MapSet.new())

  defp find(scope, id, payload, options, cursor, seen) do
    with {:ok, page} <- list(scope, %{cursor: cursor, search: "", filters: %{}}, payload, options) do
      case Enum.find(page.voices, &(&1.id == id)) do
        nil when is_binary(page.nextCursor) ->
          if MapSet.size(seen) < 20 and not MapSet.member?(seen, page.nextCursor),
            do:
              find(
                scope,
                id,
                payload,
                options,
                page.nextCursor,
                MapSet.put(seen, page.nextCursor)
              ),
            else: {:error, :voice_catalog_unavailable}

        voice ->
          {:ok, voice}
      end
    end
  end

  def preview(scope, id, payload, options) do
    with {:ok, body} <-
           HTTP.get(
             @origin <> "/tts/v1/voice:preview",
             headers(payload),
             %{model_id: scope.model, voice_id: id},
             options
           ),
         %{"audioContent" => encoded} when is_binary(encoded) and encoded != "" <- body,
         {:ok, audio} <- Base.decode64(encoded) do
      {:ok, audio}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_voice_catalog_response}
    end
  end

  defp headers(%{"api_key" => key}), do: [{"authorization", "Basic " <> key}]

  defp entries(rows) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, voices} ->
      case entry(row) do
        {:ok, voice} -> {:cont, {:ok, [voice | voices]}}
        :error -> {:halt, {:error, :invalid_voice_catalog_response}}
      end
    end)
    |> case do
      {:ok, voices} -> {:ok, Enum.reverse(voices)}
      error -> error
    end
  end

  defp entry(%{"voiceId" => id, "displayName" => name} = row) do
    description = Map.get(row, "description", "")
    language = Map.get(row, "languageCode", "")

    if Query.valid_id?(id) and Query.text?(name, 256) and Query.text?(description, 4096) and
         Query.text?(language, 128) do
      attrs =
        if language == "",
          do: [],
          else: [%{key: "language", label: "Native language", value: language}]

      {:ok, %{id: id, name: name, description: description, attributes: attrs}}
    else
      :error
    end
  end

  defp entry(_), do: :error
end
