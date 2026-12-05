defmodule Vxpipe.Calls.MCPCredentialFields do
  @moduledoc "Fixed credential field identifiers for the public MCP connection summary."

  @oauth ~w(client_id client_secret private_key key_id access_token refresh_token)
  @allowed ~w(bearer_token username password request_header request_headers authorization_parameter token_parameter) ++
             @oauth

  def from_secrets(method, secrets) do
    fields =
      case method do
        "bearer" -> if present?(secrets["token"]), do: ["bearer_token"], else: []
        "basic" -> present(secrets, ~w(username password))
        "oauth" -> present(secrets, @oauth)
        _ -> []
      end

    fields ++
      rows(secrets["headers"], "request_header") ++
      rows(secrets["authorization_parameters"], "authorization_parameter") ++
      rows(secrets["token_parameters"], "token_parameter")
  end

  def public(%{status: "revoked"}), do: []

  def public(%{credential_fields: fields}) when is_list(fields),
    do: Enum.filter(fields, &(&1 in @allowed))

  def public(%{auth_method: "bearer"}), do: ["bearer_token"]
  def public(%{auth_method: "basic"}), do: ~w(username password)
  def public(%{auth_method: "headers"}), do: ["request_headers"]
  def public(%{auth_method: "oauth"}), do: ["access_token"]
  def public(_), do: []

  defp present(secrets, keys), do: Enum.filter(keys, &present?(secrets[&1]))
  defp present?(value), do: is_binary(value) and byte_size(value) > 0

  defp rows(entries, field) when is_list(entries),
    do: for(%{"value" => v} <- entries, present?(v), do: field)

  defp rows(_, _), do: []
end
