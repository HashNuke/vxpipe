defmodule Vxpipe.Providers.MorseCodeApi.CredentialValidation do
  @moduledoc "Describes reachability of the chosen Morse origin. New bindings probe with no key; legacy keys still probe the configured origin."
  @behaviour Vxpipe.Providers.CredentialValidation
  alias Vxpipe.Providers.MorseCodeApi.{Credential, Endpoint}

  @impl true
  def request(kind, payload) do
    with :ok <- Credential.validate(kind, payload) do
      if Map.has_key?(payload, "base_url") do
        probe_explicit_origin(payload)
      else
        probe_legacy_origin(payload)
      end
    else
      {:error, :invalid_provider_auth} = error -> error
    end
  end

  # Explicit origins never carry the legacy compatibility key, even when a
  # migrating payload still contains one. Trust is resolved immediately
  # before the network fetch.
  defp probe_explicit_origin(%{"base_url" => origin}) when is_binary(origin) do
    case Endpoint.resolve_tenant_origin(origin) do
      {:ok, endpoint} ->
        {:ok, [url: endpoint.http <> "/v1/models", headers: [{"accept", "application/json"}]]}

      {:error, _reason} ->
        {:error, :invalid_provider_auth}
    end
  end

  defp probe_legacy_origin(%{"api_key" => key}) when is_binary(key) do
    case Endpoint.configured() do
      {:ok, endpoint} ->
        {:ok,
         [
           url: endpoint.http <> "/v1/models",
           headers: [{"accept", "application/json"}, {"xi-api-key", key}]
         ]}

      {:error, _reason} ->
        {:error, :provider_validation_unavailable}
    end
  end
end
