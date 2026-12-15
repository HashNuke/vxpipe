defmodule Vxpipe.Calls.SIPCredentials do
  @moduledoc """
  Private host operations for a dedicated tenant Telnyx SIP service.
  The service pins the tenant API credential and carrier connection.
  """

  alias Vxpipe.Calls.{ProviderAuth, Repositories, TelephonyService}

  @derive {Inspect, only: []}
  @enforce_keys [:username, :password]
  defstruct @enforce_keys
  @type t :: %__MODULE__{username: binary(), password: binary()}

  def put(tenant, name, username, password, options \\ []) do
    with {:ok, login} <- new(username, password) do
      call(tenant, name, {:put, login}, options)
    end
  end

  def new(username, password) do
    if is_binary(username) and Regex.match?(~r/\A[A-Za-z0-9]{4,32}\z/, username) and
         is_binary(password) and byte_size(password) in 8..128 and String.valid?(password) do
      {:ok, %__MODULE__{username: username, password: password}}
    else
      {:error, :invalid_sip_credentials}
    end
  end

  def fetch(tenant, name, id, options \\ []), do: call(tenant, name, {:fetch, id}, options)
  def revoke(tenant, name, id, options \\ []), do: call(tenant, name, {:revoke, id}, options)

  defp call(tenant, name, operation, options) do
    with :ok <- ProviderAuth.tenant_key(tenant),
         :ok <- TelephonyService.identifier(name),
         {:ok, {module, _} = repository} <-
           Repositories.fetch(options, :telephony_service_repository),
         true <- Code.ensure_loaded?(module) and function_exported?(module, :sip_credentials, 4) do
      Repositories.call(repository, :sip_credentials, [tenant, name, operation])
    else
      _ -> {:error, :provider_credential_unavailable}
    end
  end
end
