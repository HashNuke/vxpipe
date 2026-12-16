defmodule Vxpipe.Calls.Repositories do
  @moduledoc false

  @spec fetch(
          keyword(),
          :archive_repository
          | :admin_repository
          | :artifact_repository
          | :usage_repository
          | :latency_repository
          | :access_key_repository
          | :credential_repository
          | :data_destination_repository
          | :data_request_repository
          | :variable_grant_repository
          | :demo_tenant_repository
          | :operator_login_challenge_repository
          | :operator_api_key_repository
          | :mcp_oauth_grant_repository
          | :mcp_oauth_refresh
          | :mcp_oauth_completion
          | :mcp_oauth_preparation
          | :mcp_oauth_attempt_repository
          | :mcp_connection_repository
          | :mcp_catalog_refresh_repository
          | :mcp_preflight
          | :mcp_connection_probe
          | :provider_credential_repository
          | :provider_credential_validator
          | :telephony_service_repository
          | :flow_repository
          | :call_repository
          | :call_details_inspection_repository
          | :inspection_repository
          | :publication_repository
        ) ::
          {:ok, {module(), term()}} | {:error, :repository_unavailable}
  def fetch(options, key) do
    configured = Application.get_env(:vxpipe_calls, Vxpipe.Calls, [])

    case Keyword.get(options, key, Keyword.get(configured, key)) do
      {module, context} when is_atom(module) -> {:ok, {module, context}}
      _unavailable -> {:error, :repository_unavailable}
    end
  end

  @spec call({module(), term()}, atom(), list()) :: term()
  def call({module, context}, function, arguments) do
    apply(module, function, [context | arguments])
  end
end
