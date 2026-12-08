defmodule Vxpipe.Providers.MorseCodeApi.Credential do
  @moduledoc "Morse origin bindings. New bindings persist a base URL with no key; legacy compatibility keys still validate."
  @behaviour Vxpipe.Providers.Credential

  alias Vxpipe.Providers.MorseCodeApi.Endpoint

  @impl true
  def auth_kind, do: "api_key"
  @impl true
  def preview_fields, do: [%{field: "api_key", label: "API key", display: :last_four}]

  @impl true
  def setting_fields, do: ["base_url"]

  @impl true
  def setting_defaults, do: %{"base_url" => Endpoint.hosted_origin()}

  @impl true
  def validate("api_key", %{"base_url" => origin} = payload)
      when map_size(payload) == 1 do
    if valid_tenant_origin?(origin), do: :ok, else: {:error, :invalid_provider_auth}
  end

  def validate("api_key", %{"api_key" => key, "base_url" => origin} = payload)
      when map_size(payload) == 2 do
    if valid_legacy_key?(key) and valid_tenant_origin?(origin),
      do: :ok,
      else: {:error, :invalid_provider_auth}
  end

  @impl true
  def validate("api_key", %{"api_key" => key} = payload)
      when map_size(payload) == 1 and is_binary(key) and byte_size(key) <= 8_192 do
    if String.valid?(key) and String.trim(key) != "" and Regex.match?(~r/\A[\x20-\x7E]+\z/, key),
      do: :ok,
      else: {:error, :invalid_provider_auth}
  end

  def validate(_kind, _payload), do: {:error, :invalid_provider_auth}

  @doc """
  Settings to display for an existing stored payload.

  Explicit URLs are shown as stored so they stay editable even when the
  operator no longer trusts them. Key-only bindings show the actual
  configured origin; with no configuration there is no origin to show, so
  an explicit empty choice is returned instead of a misrepresenting default.
  """
  @spec stored_settings(map()) :: %{optional(String.t()) => String.t()}
  def stored_settings(payload) when is_map(payload) do
    if is_binary(Map.get(payload, "base_url")) do
      %{"base_url" => payload["base_url"]}
    else
      case Endpoint.configured() do
        {:ok, endpoint} -> %{"base_url" => endpoint.http}
        {:error, _reason} -> %{}
      end
    end
  end

  def stored_settings(_payload), do: %{}

  @doc """
  Merges saved payload with changes, dropping the legacy compatibility key
  whenever an explicit origin is present so it can never leak to a new origin.
  """
  @spec merge_for_save(map(), map()) :: map()
  def merge_for_save(stored, changes) when is_map(stored) and is_map(changes) do
    merged = Map.merge(stored, changes)

    if is_binary(Map.get(merged, "base_url")),
      do: Map.delete(merged, "api_key"),
      else: merged
  end

  @doc "Syntactic validity without trust, for loading stored records."
  @spec stored_valid?(String.t(), map()) :: boolean()
  def stored_valid?("api_key", %{"base_url" => origin} = payload) when is_binary(origin) do
    case Endpoint.new(origin, allow_http?: true) do
      {:ok, _endpoint} ->
        case Map.get(payload, "api_key") do
          nil -> map_size(payload) == 1
          key -> map_size(payload) == 2 and valid_legacy_key?(key)
        end

      {:error, _reason} ->
        false
    end
  end

  def stored_valid?("api_key", %{"api_key" => key} = payload) when map_size(payload) == 1,
    do: valid_legacy_key?(key)

  def stored_valid?(_kind, _payload), do: false

  defp valid_legacy_key?(key) when is_binary(key) and byte_size(key) <= 8_192 do
    String.valid?(key) and String.trim(key) != "" and
      Regex.match?(~r/\A[\x20-\x7E]+\z/, key)
  end

  defp valid_legacy_key?(_key), do: false

  defp valid_tenant_origin?(origin) when is_binary(origin) do
    case Endpoint.resolve_tenant_origin(origin) do
      {:ok, _endpoint} -> true
      {:error, _reason} -> false
    end
  end

  defp valid_tenant_origin?(_origin), do: false
end
