defmodule Vxpipe.Providers.MiniMax.Voices do
  @moduledoc "Authoring-time discovery for the effective regional account."
  alias Vxpipe.CallEngine.VoiceCatalog.{HTTP, Query}
  alias Vxpipe.Providers.MiniMax.{CredentialValidation, TTS}

  @groups [
    {"system_voice", "system", "System"},
    {"voice_cloning", "voice_cloning", "Cloned"},
    {"voice_generation", "voice_generation", "Generated"}
  ]

  def catalog_policy, do: {:cached, :credential}

  def filters do
    [
      %{
        key: "type",
        label: "Voice type",
        type: "select",
        options: Enum.map(@groups, fn {_, value, label} -> %{value: value, label: label} end)
      }
    ]
  end

  def list(_scope, query, payload, options) do
    with {:ok, voices} <- catalog(payload, options), do: Query.page(voices, query)
  end

  def get(_scope, id, payload, options) do
    with {:ok, voices} <- catalog(payload, options), do: {:ok, Enum.find(voices, &(&1.id == id))}
  end

  def catalog(payload, options) do
    with {:ok, request} <- CredentialValidation.request("api_key", payload),
         {:ok, body} <- HTTP.post(request[:url], request[:headers], request[:json], options),
         :ok <- status(body) do
      groups(body)
    else
      {:error, reason}
      when reason in [:invalid_provider_auth, :provider_validation_unsupported] ->
        {:error, :voice_catalog_credentials_rejected}

      error ->
        error
    end
  end

  defp status(%{"base_resp" => %{"status_code" => 0}}), do: :ok

  defp status(%{"base_resp" => %{"status_code" => 1002}}),
    do: {:error, :voice_catalog_rate_limited}

  defp status(%{"base_resp" => %{"status_code" => code}}) when code in [2049, 1004],
    do: {:error, :voice_catalog_credentials_rejected}

  defp status(_), do: {:error, :voice_catalog_unavailable}

  defp groups(body) do
    Enum.reduce_while(@groups, {:ok, []}, fn {field, type, _}, {:ok, acc} ->
      case entries(Map.get(body, field) || [], type, acc) do
        {:ok, next} -> {:cont, {:ok, next}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, voices} -> {:ok, Enum.reverse(voices)}
      error -> error
    end
  end

  defp entries([], _, acc), do: {:ok, acc}

  defp entries([%{"voice_id" => id} = row | rest], type, acc) do
    name = Map.get(row, "voice_name") || id

    if TTS.valid_voice?(id) and Query.text?(name, 256) do
      entry = %{
        id: id,
        name: name,
        attributes: [%{key: "type", label: "Voice type", value: type}]
      }

      entries(rest, type, [entry | acc])
    else
      {:error, :invalid_voice_catalog_response}
    end
  end

  defp entries(_, _, _), do: {:error, :invalid_voice_catalog_response}
end
