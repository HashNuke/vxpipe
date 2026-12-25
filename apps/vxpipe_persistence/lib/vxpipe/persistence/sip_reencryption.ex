defmodule Vxpipe.Persistence.SIPReencryption do
  @moduledoc "Rewraps PBX and Telnyx logins without changing registration or credential revisions."
  import Ecto.Query

  alias Vxpipe.Persistence.{
    CredentialCipher,
    CredentialKeyring,
    SIPAccountStore,
    SIPCredentialStore
  }

  alias Vxpipe.Persistence.Schema.{SIPAccount, TelephonyService}

  @private [log: false, telemetry_event: nil]

  def run(ctx, size) when is_integer(size) and size in 1..500 do
    repo = ctx[:repo]

    with {:ok, id, _} <- CredentialKeyring.current(ctx[:keyring]) do
      repo.transaction(
        fn ->
          accounts = batch(ctx, id, SIPAccount, :key_id, size)
          accounts + batch(ctx, id, TelephonyService, :sip_key_id, remaining(size, accounts))
        end,
        @private
      )
    end
  end

  def run(_, _), do: {:error, :invalid_reencryption_batch_size}

  @doc false
  def remaining(size, accounts), do: size - accounts

  defp batch(_, _, _, _, 0), do: 0

  defp batch(ctx, id, schema, column, size) do
    query =
      from(r in schema,
        join: t in assoc(r, :tenant),
        where: field(r, ^column) != ^id,
        order_by: r.id,
        limit: ^size,
        lock: fragment("FOR UPDATE OF ? SKIP LOCKED", r),
        select: {t.key, r}
      )

    repo = ctx[:repo]
    rows = repo.all(query, @private)

    Enum.each(rows, fn {tenant, row} ->
      {identity, previous, ciphertext, payload_column} = fields(tenant, row)

      with {:ok, payload} <-
             CredentialCipher.decrypt(ctx[:keyring], identity, previous, ciphertext),
           {:ok, ^id, encrypted} <- CredentialCipher.encrypt(ctx[:keyring], identity, payload) do
        updates = [set: [{column, id}, {payload_column, encrypted}]]
        {1, _} = repo.update_all(from(r in schema, where: r.id == ^row.id), updates, @private)
      else
        _ -> repo.rollback(:sip_reencryption_failed)
      end
    end)

    length(rows)
  end

  defp fields(tenant, %SIPAccount{} = row),
    do: {SIPAccountStore.identity(tenant, row), row.key_id, row.ciphertext, :ciphertext}

  defp fields(tenant, %TelephonyService{} = row),
    do:
      {SIPCredentialStore.stored_identity(tenant, row), row.sip_key_id, row.sip_ciphertext,
       :sip_ciphertext}
end
