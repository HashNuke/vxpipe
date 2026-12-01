defmodule Vxpipe.Providers.FishAudio.Voices do
  @moduledoc false
  alias Vxpipe.CallEngine.VoiceCatalog.{HTTP, Query}
  alias Vxpipe.Providers.FishAudio.TTS
  @endpoint "https://api.fish.audio/model"

  def catalog_policy, do: :live

  def filters do
    [
      %{key: "language", label: "Language", type: "language"},
      %{key: "self", label: "Workspace voices", type: "boolean"}
    ]
  end

  def list(scope, query, payload, options) do
    with {:ok, headers} <- headers(payload),
         {:ok, page} <- page(query.cursor),
         params =
           Map.merge(query.filters, %{
             "title" => query.search,
             "page_size" => Query.page_size(),
             "page_number" => page
           }),
         {:ok, body} <- HTTP.get(@endpoint, headers, params, options),
         %{"items" => rows, "total" => total}
         when is_list(rows) and length(rows) <= 50 and is_integer(total) and total >= 0 <- body,
         {:ok, voices} <- entries(rows, scope.model) do
      more = Map.get(body, "has_more")

      next =
        if more == true or (is_nil(more) and page * Query.page_size() < total),
          do: Integer.to_string(page + 1)

      {:ok, %{voices: voices, nextCursor: next}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_voice_catalog_response}
    end
  end

  def get(scope, id, payload, options) do
    with {:ok, headers} <- headers(payload),
         {:ok, body} <- HTTP.get(@endpoint <> "/" <> id, headers, %{}, options) do
      case body do
        %{"_id" => ^id} = row -> entry(row, scope.model)
        _ -> {:error, :invalid_voice_catalog_response}
      end
    else
      {:error, :voice_not_found} -> {:ok, nil}
      error -> error
    end
  end

  defp headers(payload) do
    case Vxpipe.Providers.APIKeyCredential.validate("api_key", payload) do
      :ok -> {:ok, [{"authorization", "Bearer " <> Map.fetch!(payload, "api_key")}]}
      {:error, _} -> {:error, :voice_catalog_credentials_rejected}
    end
  end

  defp page(nil), do: {:ok, 1}

  defp page(cursor) do
    case Integer.parse(cursor) do
      {page, ""} when page in 1..1_000_000 -> {:ok, page}
      _ -> {:error, :invalid_voice_query}
    end
  end

  defp entries(rows, model) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, voices} ->
      case entry(row, model) do
        {:ok, nil} -> {:cont, {:ok, voices}}
        {:ok, voice} -> {:cont, {:ok, [voice | voices]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, voices} -> {:ok, Enum.reverse(voices)}
      error -> error
    end
  end

  defp entry(%{"dmca_taken_down" => true}, _), do: {:ok, nil}
  defp entry(%{"takedown_category" => value}, _) when not is_nil(value), do: {:ok, nil}
  defp entry(%{"type" => "svc"}, _), do: {:ok, nil}

  defp entry(%{"state" => state}, _) when state in ["training", "failed", "created"],
    do: {:ok, nil}

  defp entry(%{"type" => "tts", "state" => "trained", "_id" => id, "title" => name} = row, model) do
    languages = Map.get(row, "languages", [])
    description = Map.get(row, "description", "")

    with {:ok, _} <- TTS.public_options(model: model, voice: id),
         true <-
           Query.text?(name, 256) and String.trim(name) != "" and Query.text?(description, 4096),
         true <-
           is_list(languages) and length(languages) <= 100 and
             Enum.all?(languages, &Query.text?(&1, 64)) do
      {:ok,
       %{
         id: id,
         name: name,
         description: description,
         attributes:
           Enum.map(
             Enum.uniq(languages),
             &%{key: "language-" <> &1, label: "Language", value: &1}
           )
       }}
    else
      _ -> {:error, :invalid_voice_catalog_response}
    end
  end

  defp entry(_, _), do: {:error, :invalid_voice_catalog_response}
end
