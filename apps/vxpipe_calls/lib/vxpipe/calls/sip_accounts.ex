defmodule Vxpipe.Calls.SIPAccounts do
  @moduledoc """
  Trusted tenant operations for private Asterisk registrations. The host supplies
  its PBX policy when saving. Only the Gateway resolves a private login.
  """

  alias Vxpipe.Calls.{ProviderAuth, Repositories}

  @fields ~w(id version name server port username auth extension password)
  @invalid {:error, :invalid_sip_account}
  @id ~r/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/
  @user ~r/\A[A-Za-z0-9][A-Za-z0-9_.-]{0,63}\z/
  @host ~r/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\z/
  @derive {Inspect, only: [:id, :version]}
  defstruct [
    :tenant_key,
    :id,
    :version,
    :credential_revision,
    :name,
    :server,
    :port,
    :username,
    :auth,
    :extension,
    :service,
    :password
  ]

  def list(tenant, options \\ []) do
    with :ok <- ProviderAuth.tenant_key(tenant), do: call(options, {:list, tenant})
  end

  @doc "Host-only registration directory. Entries exclude the private password."
  def active(options \\ []), do: call(options, :active)

  def resolve(tenant, id, options \\ []) do
    with :ok <- identify(tenant, id), do: call(options, {:resolve, tenant, id})
  end

  def remove(tenant, id, version, options \\ []) do
    with :ok <- identify(tenant, id),
         true <- valid_version?(version) do
      call(options, {:remove, tenant, id, version})
    else
      _ -> @invalid
    end
  end

  def save(tenant, attributes, options \\ [])

  def save(tenant, attrs, options) when is_map(attrs) do
    with :ok <- ProviderAuth.tenant_key(tenant),
         true <- Map.keys(attrs) -- @fields == [],
         {:ok, change} <- parse(tenant, attrs),
         :ok <- authorize(change, options) do
      call(options, {:save, change})
    else
      {:error, _} = error -> error
      _ -> @invalid
    end
  end

  def save(_, _, _), do: @invalid

  defp parse(tenant, attrs) do
    change = %__MODULE__{
      tenant_key: tenant,
      id: attrs["id"],
      version: attrs["version"],
      name: attrs["name"],
      server: attrs["server"],
      port: attrs["port"],
      username: attrs["username"],
      auth: optional(attrs["auth"]),
      extension: optional(attrs["extension"]),
      password: optional(attrs["password"])
    }

    if valid_fields?(change) and valid_edit?(change) do
      {:ok, %{change | server: String.downcase(change.server, :ascii)}}
    else
      @invalid
    end
  end

  defp valid_fields?(change) do
    printable?(change.name, 128) and String.trim(change.name) != "" and
      printable?(change.server, 253) and
      Regex.match?(@host, String.downcase(change.server, :ascii)) and
      change.port in 1..65535 and user?(change.username) and
      (is_nil(change.auth) or user?(change.auth)) and
      (is_nil(change.extension) or
         (is_binary(change.extension) and Regex.match?(~r/\A[0-9]{1,32}\z/, change.extension)))
  end

  defp valid_edit?(%{id: nil, version: nil, password: password}), do: printable?(password, 256)

  defp valid_edit?(change) do
    valid_id?(change.id) and valid_version?(change.version) and
      (is_nil(change.password) or printable?(change.password, 256))
  end

  defp identify(tenant, id) do
    if ProviderAuth.tenant_key(tenant) == :ok and valid_id?(id), do: :ok, else: @invalid
  end

  defp valid_id?(value), do: is_binary(value) and Regex.match?(@id, value)
  defp valid_version?(value), do: value in 1..9_007_199_254_740_991
  defp user?(value), do: is_binary(value) and Regex.match?(@user, value)

  defp printable?(value, max),
    do:
      is_binary(value) and byte_size(value) in 1..max and String.valid?(value) and
        not Regex.match?(~r/[\x00-\x1f\x7f]/, value)

  defp optional(""), do: nil
  defp optional(value), do: value

  defp authorize(change, options) do
    allow = Keyword.get(options, :sip_server_allowed?)

    if is_function(allow, 2) and allow.(change.server, change.port) == true,
      do: :ok,
      else: {:error, :sip_server_not_allowed}
  end

  defp call(options, operation) do
    with {:ok, {module, _} = repository} <-
           Repositories.fetch(options, :telephony_service_repository),
         true <- Code.ensure_loaded?(module) and function_exported?(module, :sip_accounts, 2) do
      Repositories.call(repository, :sip_accounts, [operation])
    else
      _ -> {:error, :repository_unavailable}
    end
  end
end
