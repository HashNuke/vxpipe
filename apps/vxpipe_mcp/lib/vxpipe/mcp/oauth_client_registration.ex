defmodule Vxpipe.MCP.OAuthClientRegistration do
  @moduledoc "Owned DCR request builder; validates installation metadata without network side effects."

  def build_request(request) when is_map(request) do
    with :ok <- validate_required(request) do
      {:ok, build_body(request)}
    end
  end

  def build_request(_), do: {:error, :invalid_registration_request}

  defp validate_required(request) do
    required = [:registration_endpoint, :client_name, :application_type, :redirect_uris]
    missing = Enum.filter(required, &(not Map.has_key?(request, &1) or is_nil(request[&1])))

    case missing do
      [] ->
        with :ok <- validate_application_type(request[:application_type]) do
          validate_redirects(request[:redirect_uris])
        end

      fields ->
        {:error, {:missing_required_fields, fields}}
    end
  end

  defp validate_application_type(type) when type in ["native", "web"], do: :ok
  defp validate_application_type(type), do: {:error, {:invalid_application_type, type}}

  defp validate_redirects(uris) when is_list(uris) do
    invalid =
      Enum.filter(uris, fn
        uri when is_binary(uri) ->
          case URI.parse(uri) do
            %URI{scheme: "https"} -> false
            %URI{scheme: "http", host: host} when host in ["localhost", "127.0.0.1"] -> false
            _ -> true
          end

        _ ->
          true
      end)

    case invalid do
      [] -> :ok
      uris -> {:error, {:invalid_redirect_uris, uris}}
    end
  end

  defp validate_redirects(_), do: {:error, :redirect_uris_must_be_list}

  defp build_body(request) do
    base = %{
      client_name: request[:client_name],
      application_type: request[:application_type],
      redirect_uris: request[:redirect_uris],
      grant_types: Map.get(request, :grant_types, ["authorization_code"]),
      response_types: Map.get(request, :response_types, ["code"]),
      scope: Map.get(request, :scope, ""),
      token_endpoint_auth_method: Map.get(request, :token_endpoint_auth_method, "none")
    }

    optional = [
      :client_uri,
      :logo_uri,
      :contacts,
      :tos_uri,
      :policy_uri,
      :software_id,
      :software_version
    ]

    Enum.reduce(optional, base, fn field, acc ->
      case Map.get(request, field) do
        nil -> acc
        value -> Map.put(acc, field, value)
      end
    end)
  end
end
