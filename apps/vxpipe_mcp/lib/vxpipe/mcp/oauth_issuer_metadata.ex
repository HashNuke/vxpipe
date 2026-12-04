defmodule Vxpipe.MCP.OAuthIssuerMetadata do
  @moduledoc "Owned issuer and required-endpoint validation for authorization-server metadata."

  alias Vxpipe.MCP.OAuthEndpointPolicy

  def validate_metadata(metadata, expected_issuer, opts \\ [])

  def validate_metadata(metadata, expected_issuer, opts)
      when is_map(metadata) and is_list(opts) do
    with :ok <- validate_issuer(metadata["issuer"], expected_issuer),
         :ok <- validate_required_endpoints(metadata) do
      OAuthEndpointPolicy.validate_metadata(metadata, expected_issuer, opts)
    end
  end

  def validate_metadata(_, _, _), do: {:error, :invalid_authorization_server_issuer}

  defp validate_issuer(nil, _expected), do: {:error, :missing_authorization_server_issuer}
  defp validate_issuer("", _expected), do: {:error, :invalid_authorization_server_issuer}
  defp validate_issuer(issuer, issuer) when is_binary(issuer), do: :ok

  defp validate_issuer(actual, _expected) when is_binary(actual),
    do: {:error, {:issuer_mismatch, actual: actual}}

  defp validate_issuer(_, _), do: {:error, :invalid_authorization_server_issuer}

  defp validate_required_endpoints(metadata) do
    required = ["authorization_endpoint", "token_endpoint"]
    missing = Enum.reject(required, &Map.has_key?(metadata, &1))

    case missing do
      [] -> :ok
      [field | _] -> {:error, {:missing_required_field, field}}
    end
  end
end
