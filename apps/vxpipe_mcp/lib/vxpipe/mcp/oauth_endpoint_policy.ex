defmodule Vxpipe.MCP.OAuthEndpointPolicy do
  @moduledoc """
  Owned validation of authorization-server endpoint URLs.

  Origin derivation and allow-list checks are adapted from ExMCP's endpoint
  policy (MIT, Copyright (c) 2025 ExMCP Contributors); see NOTICE.
  """

  @fields ~w(authorization_endpoint token_endpoint registration_endpoint introspection_endpoint revocation_endpoint userinfo_endpoint jwks_uri)

  def validate_metadata(metadata, issuer, opts \\ [])

  def validate_metadata(metadata, issuer, opts)
      when is_map(metadata) and is_binary(issuer) and is_list(opts) do
    with {:ok, issuer_origin} <- exact_origin(issuer, opts),
         {:ok, allowed} <- allowed_origins(opts) do
      metadata
      |> Map.take(@fields)
      |> Enum.reduce_while(:ok, fn {field, endpoint}, :ok ->
        case validate_endpoint(endpoint, issuer_origin, allowed, opts) do
          :ok -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, {:invalid_endpoint, field, reason}}}
        end
      end)
    end
  end

  def validate_metadata(_, _, _), do: {:error, :invalid_metadata}

  def exact_origin(url, opts \\ [])

  def exact_origin(url, opts) when is_binary(url) and is_list(opts) do
    with :ok <- validate_url_form(url, opts),
         {:ok, %URI{} = uri} <- URI.new(url),
         true <- is_binary(uri.host) do
      scheme = String.downcase(uri.scheme)
      host = String.downcase(uri.host)
      host = if String.contains?(host, ":"), do: "[#{host}]", else: host
      port = canonical_port(scheme, uri.port)
      {:ok, "#{scheme}://#{host}#{if port, do: ":#{port}", else: ""}"}
    else
      {:error, _} -> {:error, :invalid_uri}
      false -> {:error, :invalid_uri}
    end
  end

  def exact_origin(_url, _opts), do: {:error, :invalid_uri}

  defp allowed_origins(opts) do
    case Keyword.get(opts, :allowed_endpoint_origins, []) do
      origins when is_list(origins) ->
        Enum.reduce_while(origins, {:ok, []}, fn origin, {:ok, acc} ->
          case exact_origin(origin, opts) do
            {:ok, ^origin} -> {:cont, {:ok, [origin | acc]}}
            _ -> {:halt, {:error, :invalid_allowed_endpoint_origin}}
          end
        end)

      _ ->
        {:error, :invalid_allowed_endpoint_origins}
    end
  end

  defp validate_endpoint(endpoint, issuer_origin, allowed, opts) when is_binary(endpoint) do
    with {:ok, endpoint_origin} <- exact_origin(endpoint, opts) do
      if endpoint_origin == issuer_origin or endpoint_origin in allowed,
        do: :ok,
        else: {:error, :cross_origin}
    end
  end

  defp validate_endpoint(_, _, _, _), do: {:error, :invalid_uri}

  defp validate_url_form(url, opts) do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil} = uri}
      when is_binary(host) ->
        if valid_host?(host) and (is_nil(uri.port) or uri.port in 1..65_535),
          do: :ok,
          else: {:error, :invalid_uri}

      {:ok, %URI{scheme: "http", host: host, userinfo: nil, fragment: nil} = uri}
      when is_binary(host) ->
        if opts[:allow_insecure_loopback] == true and host in ["localhost", "127.0.0.1", "::1"] and
             (is_nil(uri.port) or uri.port in 1..65_535),
           do: :ok,
           else: {:error, :invalid_uri}

      _ ->
        {:error, :invalid_uri}
    end
  end

  defp valid_host?(host),
    do: byte_size(host) <= 253 and String.match?(host, ~r/^[A-Za-z0-9.:-]+$/)

  defp canonical_port("https", port) when port in [nil, 443], do: nil
  defp canonical_port("http", port) when port in [nil, 80], do: nil
  defp canonical_port(_scheme, port), do: port
end
