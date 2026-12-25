defmodule Vxpipe.Persistence.CredentialVerification do
  @moduledoc "Authenticates existing envelopes during restore checks without rewriting records."
  import Ecto.Query

  alias Vxpipe.Persistence.{
    CredentialCipher,
    ProviderCredentialStore,
    SIPAccountStore,
    SIPCredentialStore,
    TenantWebhookKeys
  }

  alias Vxpipe.Persistence.MCP.{ConnectionStore, OAuthAttemptStore, SecretCipher}

  alias Vxpipe.Persistence.Schema.{
    DataDestination,
    MCPConnection,
    MCPOAuthAttempt,
    ProviderCredential,
    SIPAccount,
    TelephonyService,
    TenantWebhookKey
  }

  @private [log: false, telemetry_event: nil]
  @sources [
    {ProviderCredential, :encryption_key_id, :encrypted_payload, CredentialCipher},
    {MCPConnection, :encryption_key_id, :encrypted_payload, SecretCipher},
    {MCPOAuthAttempt, :encryption_key_id, :encrypted_payload, SecretCipher},
    {TenantWebhookKey, :key_id, :ciphertext, CredentialCipher},
    {SIPAccount, :key_id, :ciphertext, CredentialCipher},
    {TelephonyService, :sip_key_id, :sip_ciphertext, CredentialCipher}
  ]

  def verify(repo, ring) do
    cond do
      repo.exists?(from(d in DataDestination, where: not is_nil(d.key_id)), @private) ->
        {:error, :legacy_destination_credentials}

      Enum.all?(@sources, &readable?(repo, ring, &1)) ->
        :ok

      true ->
        {:error, :credential_verification_failed}
    end
  end

  defp readable?(repo, ring, {schema, key, payload, cipher}) do
    query =
      from(r in schema,
        left_join: t in assoc(r, :tenant),
        where: not is_nil(field(r, ^key)),
        select: {r, t.key}
      )

    query
    |> repo.stream([max_rows: 100] ++ @private)
    |> Enum.all?(fn {row, tenant} ->
      binding = identity(row, tenant)

      case cipher.decrypt(ring, binding, Map.fetch!(row, key), Map.fetch!(row, payload)) do
        {:ok, payload} -> valid_binding?(row, payload)
        _ -> false
      end
    end)
  end

  defp valid_binding?(%MCPOAuthAttempt{} = row, payload),
    do: OAuthAttemptStore.matches_binding?(row, payload)

  defp valid_binding?(_, _), do: true

  defp owner(%{tenant_id: nil}, _), do: :platform
  defp owner(_, tenant), do: tenant

  defp identity(%ProviderCredential{} = row, tenant),
    do: ProviderCredentialStore.metadata(row, tenant)

  defp identity(%MCPConnection{} = row, tenant),
    do: ConnectionStore.identity(row, owner(row, tenant))

  defp identity(%MCPOAuthAttempt{} = row, tenant),
    do: OAuthAttemptStore.identity(owner(row, tenant), row.public_id)

  defp identity(%TenantWebhookKey{} = row, tenant), do: TenantWebhookKeys.identity(tenant, row)
  defp identity(%SIPAccount{} = row, tenant), do: SIPAccountStore.identity(tenant, row)

  defp identity(%TelephonyService{} = row, tenant),
    do: SIPCredentialStore.stored_identity(tenant, row)
end
