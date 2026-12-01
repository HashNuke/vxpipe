defmodule Vxpipe.Providers.Soniox.Voices do
  @moduledoc false
  alias Vxpipe.CallEngine.VoiceCatalog.{HTTP, Query}
  alias Vxpipe.Providers.Soniox

  def catalog_policy, do: {:cached, :credential}

  def filters do
    [
      select("gender", ~w(male female neutral)),
      select("age", ~w(young middle_aged old)),
      %{key: "accent", label: "Accent", type: "text"},
      %{key: "style", label: "Style", type: "text"},
      %{key: "use_case", label: "Use case", type: "text"}
    ]
  end

  defp select(key, values),
    do: %{
      key: key,
      label: String.capitalize(key),
      type: "select",
      options:
        Enum.map(values, &%{value: &1, label: String.capitalize(String.replace(&1, "_", " "))})
    }

  def list(scope, %{search: "", filters: filters, cursor: cursor}, payload, options) do
    params = Map.merge(filters, %{"model" => scope.model, "limit" => Query.page_size()})
    params = if cursor, do: Map.put(params, "cursor", cursor), else: params

    with :ok <- Soniox.Credential.validate("api_key", payload),
         {:ok, endpoints} <- Soniox.endpoints(payload["region"]),
         {:ok, %{"voices" => rows} = body} <-
           HTTP.get(
             endpoints.rest <> "/v1/shared-voices",
             [{"authorization", "Bearer " <> payload["api_key"]}],
             params,
             options
           ),
         true <- is_list(rows) and length(rows) <= Query.page_size(),
         next = body["next_page_cursor"],
         true <- is_nil(next) or (next != "" and next != cursor and Query.text?(next, 2048)) do
      entries = Enum.map(rows, &entry/1)

      if Enum.all?(entries),
        do: {:ok, %{voices: entries, nextCursor: next}},
        else: {:error, :invalid_voice_catalog_response}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_voice_catalog_response}
    end
  end

  def list(_, _, _, _), do: {:error, :invalid_voice_query}

  def get(scope, id, payload, options), do: lookup(scope, id, payload, options, nil, MapSet.new())

  defp lookup(scope, id, payload, options, cursor, seen) do
    with {:ok, page} <- list(scope, %{search: "", filters: %{}, cursor: cursor}, payload, options) do
      cond do
        voice = Enum.find(page.voices, &(&1.id == id)) ->
          {:ok, voice}

        is_nil(page.nextCursor) ->
          {:ok, nil}

        MapSet.size(seen) >= 19 or MapSet.member?(seen, page.nextCursor) ->
          {:error, :invalid_voice_catalog_response}

        true ->
          lookup(scope, id, payload, options, page.nextCursor, MapSet.put(seen, page.nextCursor))
      end
    end
  end

  defp entry(%{"id" => id} = row) do
    description = row["description"] || ""

    if Query.valid_id?(id) and Query.text?(description, 4096) do
      attributes =
        Enum.flat_map(~w(accent style gender age use_case), fn key ->
          values = List.wrap(row[key])

          if values != [] and Enum.all?(values, &Query.text?(&1, 128)),
            do: [
              %{
                key: key,
                label: String.capitalize(String.replace(key, "_", " ")),
                value: Enum.join(values, ", ")
              }
            ],
            else: []
        end)

      %{id: id, name: id, description: description, attributes: attributes}
    end
  end

  defp entry(_), do: nil
end
