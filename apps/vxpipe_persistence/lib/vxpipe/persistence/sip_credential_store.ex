defmodule Vxpipe.Persistence.SIPCredentialStore do
  @moduledoc false

  alias Vxpipe.Calls.{ProviderCredential, PublicId, SIPCredentials}
  alias Vxpipe.Persistence.CredentialCipher

  @private [log: false, telemetry_event: nil]
  @unavailable {:error, :provider_credential_unavailable}

  def apply_operation(context, service, row, {:put, login}) do
    id = if row.sip_ciphertext, do: row.sip_credential_id, else: PublicId.uuid()
    payload = %{"username" => login.username, "password" => login.password}

    with {:ok, key, encrypted} <-
           CredentialCipher.encrypt(context[:keyring], identity(service, id), payload),
         {:ok, _} <-
           update(context, row, sip_credential_id: id, sip_key_id: key, sip_ciphertext: encrypted) do
      {:ok, id}
    else
      _ -> @unavailable
    end
  end

  def apply_operation(context, service, %{sip_credential_id: id} = row, {:fetch, id})
      when is_binary(id) do
    with {:ok, %{"username" => username, "password" => password}} <-
           CredentialCipher.decrypt(
             context[:keyring],
             identity(service, id),
             row.sip_key_id,
             row.sip_ciphertext
           ) do
      {:ok, %SIPCredentials{username: username, password: password}}
    else
      _ -> @unavailable
    end
  end

  def apply_operation(context, _service, %{sip_credential_id: id} = row, {:revoke, id})
      when is_binary(id) do
    # Keep a tombstone so a revoked trunk cannot become a local test service.
    case update(context, row, sip_key_id: nil, sip_ciphertext: nil) do
      {:ok, _} -> :ok
      _ -> @unavailable
    end
  end

  def apply_operation(_, _, _, _), do: @unavailable

  defp update(context, row, values) do
    repo = Keyword.fetch!(context, :repo)
    repo.update(Ecto.Changeset.change(row, values), @private)
  end

  @doc false
  def stored_identity(tenant, row) do
    identity(
      %{
        id: row.public_id,
        tenant_key: tenant,
        credential_id: row.credential_id,
        provider_connection_id: row.provider_connection_id
      },
      row.sip_credential_id
    )
  end

  # Authenticate the whole binding so ciphertext cannot be moved between services.
  defp identity(service, id) do
    %ProviderCredential{
      id: id,
      tenant_key: service.tenant_key,
      provider: "telnyx",
      auth_kind: "sip",
      name: JSON.encode!([service.id, service.credential_id, service.provider_connection_id])
    }
  end
end
