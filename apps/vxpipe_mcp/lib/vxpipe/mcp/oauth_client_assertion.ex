defmodule Vxpipe.MCP.OAuthClientAssertion do
  @moduledoc "Validated registered-client signing configuration; private key material never leaves the token adapter."
  alias Vxpipe.MCP.StaticConfiguration

  @derive {Inspect, only: []}
  @enforce_keys [:client_id, :token_endpoint, :key, :algorithm, :key_id]
  defstruct @enforce_keys

  @keys ~w(client_id token_endpoint private_key algorithm key_id)a
  @assertion_type "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"
  @lifetime 60

  defdelegate supported?(metadata),
    to: Vxpipe.MCP.OAuthCapabilities,
    as: :private_key_jwt_supported?

  def new(input, metadata) when is_map(input) and is_map(metadata) do
    with true <- Map.keys(input) -- @keys == [],
         true <- text?(input[:client_id], 2048),
         true <- is_nil(input[:key_id]) or text?(input[:key_id], 256),
         true <- input[:algorithm] in Vxpipe.MCP.OAuthCapabilities.client_assertion_algorithms(),
         true <- supported?(metadata, input.algorithm),
         true <- input[:token_endpoint] == metadata["token_endpoint"],
         {:ok, _} <- StaticConfiguration.endpoint(input[:token_endpoint]),
         {:ok, key} <- private_key(input[:private_key], input.algorithm) do
      {:ok,
       %__MODULE__{
         client_id: input.client_id,
         token_endpoint: input.token_endpoint,
         key: key,
         algorithm: input.algorithm,
         key_id: input[:key_id]
       }}
    else
      _ -> {:error, :invalid_oauth_client_assertion}
    end
  rescue
    _ -> {:error, :invalid_oauth_client_assertion}
  end

  def new(_, _), do: {:error, :invalid_oauth_client_assertion}

  def parameters(%__MODULE__{} = configured) do
    case build_assertion(configured) do
      {:ok, assertion} ->
        {:ok,
         [
           {"client_assertion_type", @assertion_type},
           {"client_assertion", assertion},
           {"client_id", configured.client_id}
         ]}

      {:error, _} = error ->
        error
    end
  end

  defp supported?(metadata, algorithm),
    do: Vxpipe.MCP.OAuthCapabilities.private_key_jwt_supported?(metadata, algorithm)

  defp build_assertion(%__MODULE__{} = configured) do
    now = System.system_time(:second)

    claims = %{
      "iss" => configured.client_id,
      "sub" => configured.client_id,
      "aud" => configured.token_endpoint,
      "exp" => now + @lifetime,
      "iat" => now,
      "jti" => generate_jti()
    }

    header = %{"alg" => configured.algorithm, "typ" => "JWT"}
    header = if configured.key_id, do: Map.put(header, "kid", configured.key_id), else: header

    with {:ok, payload} <- Jason.encode(claims) do
      jws = JOSE.JWS.from_map(header)
      {_modules, signed} = JOSE.JWK.sign(payload, jws, configured.key)
      {_modules, compact} = JOSE.JWS.compact(signed)
      {:ok, compact}
    else
      _ -> {:error, :invalid_oauth_client_assertion}
    end
  rescue
    _ -> {:error, :invalid_oauth_client_assertion}
  end

  defp generate_jti do
    :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)
  end

  defp private_key(pem, algorithm) when is_binary(pem) and byte_size(pem) in 1..16_384 do
    with {:ok, key} <- load_key(pem),
         true <- matching_key?(to_map(key), algorithm),
         do: {:ok, key}
  end

  defp private_key(_, _), do: {:error, :invalid_key}

  defp load_key(pem) when is_binary(pem) do
    if String.starts_with?(String.trim(pem), "-----BEGIN") do
      {:ok, JOSE.JWK.from_pem(pem)}
    else
      {:error, :invalid_key_format}
    end
  rescue
    _ -> {:error, :invalid_key_format}
  end

  defp to_map(%JOSE.JWK{} = key) do
    {_modules, map} = JOSE.JWK.to_map(key)
    map
  end

  defp matching_key?(%{"kty" => "RSA", "n" => modulus, "d" => private}, algorithm)
       when algorithm in ["RS256", "PS256"] and is_binary(private) and byte_size(private) > 0 do
    with {:ok, bytes} <- Base.url_decode64(modulus, padding: false),
         value = :binary.decode_unsigned(bytes),
         do: value >= Integer.pow(2, 2047) and value < Integer.pow(2, 8192)
  end

  defp matching_key?(%{"kty" => "EC", "crv" => "P-256", "d" => private}, "ES256"),
    do: is_binary(private) and byte_size(private) > 0

  defp matching_key?(_, _), do: false

  defp text?(value, max),
    do:
      is_binary(value) and byte_size(value) in 1..max and
        String.valid?(value) and not Regex.match?(~r/[\x00-\x1f\x7f]/, value)
end
