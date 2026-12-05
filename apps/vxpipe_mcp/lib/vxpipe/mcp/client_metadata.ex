defmodule Vxpipe.MCP.ClientMetadata do
  @moduledoc "Public metadata for this installation as an outbound MCP OAuth client."

  @document_path "/oauth/client-metadata.json"
  @callback_path "/oauth/mcp/callback"

  def issuer_callback_path(issuer), do: @callback_path <> "/" <> issuer_hash(issuer)

  defp issuer_hash(issuer), do: Base.url_encode64(:crypto.hash(:sha256, issuer), padding: false)

  def for_server(origin, %{"authorization_response_iss_parameter_supported" => true}),
    do: document(origin)

  def for_server(origin, %{"issuer" => issuer}) when is_binary(issuer),
    do: scoped_document(origin, issuer_hash(issuer))

  def for_server(origin, _), do: document(origin)

  def scoped_document(origin, hash) when is_binary(hash) do
    if Regex.match?(~r/\A[A-Za-z0-9_-]{43}\z/, hash) do
      build(
        origin,
        "/oauth/issuers/" <> hash <> "/client-metadata.json",
        @callback_path <> "/" <> hash
      )
    else
      {:error, :invalid_issuer_hash}
    end
  end

  def document(origin), do: build(origin, @document_path, @callback_path)

  defp build(origin, document_path, callback_path) do
    with :ok <- canonical_https_origin(origin) do
      {:ok,
       %{
         client_id: origin <> document_path,
         client_name: "VxPipe",
         client_uri: origin,
         redirect_uris: [origin <> callback_path],
         grant_types: ["authorization_code", "refresh_token"],
         response_types: ["code"],
         token_endpoint_auth_method: "none"
       }}
    end
  end

  @doc "Metadata payload for servers that require Dynamic Client Registration."
  def registration(origin) do
    with {:ok, metadata} <- document(origin), do: {:ok, Map.delete(metadata, :client_id)}
  end

  defp canonical_https_origin(origin) when is_binary(origin) do
    with {:ok, %URI{scheme: "https", host: host, port: port} = uri} <- URI.new(origin),
         true <- is_binary(host) and host != "" and port in 1..65_535,
         true <- is_nil(uri.userinfo) and is_nil(uri.query) and is_nil(uri.fragment),
         true <- uri.path in [nil, ""],
         false <- String.contains?(origin, ["\\", " ", "\r", "\n", "\t"]),
         true <- URI.to_string(uri) == origin do
      :ok
    else
      _invalid -> {:error, :invalid_public_url}
    end
  end

  defp canonical_https_origin(_origin), do: {:error, :invalid_public_url}
end
