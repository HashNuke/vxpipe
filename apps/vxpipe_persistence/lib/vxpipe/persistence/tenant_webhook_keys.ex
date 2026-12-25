defmodule Vxpipe.Persistence.TenantWebhookKeys do
  @moduledoc "Encrypted Ed25519 signing keys shared by one tenant's webhook destinations."
  import Ecto.Query
  alias Vxpipe.Calls.{DataRequestSignature, ProviderCredential}
  alias Vxpipe.Persistence.{CredentialCipher, CredentialKeyring}
  alias Vxpipe.Persistence.Schema.{Tenant, TenantWebhookKey}

  @private [log: false, telemetry_event: nil]

  def configured(repo) do
    [repo: repo, keyring: Application.get_env(:vxpipe_persistence, :webhook_keyring)]
  end

  # Run inside the migration transaction. An existing row is never replaced.
  def backfill(ctx) do
    repo = ctx[:repo]

    missing =
      from(t in Tenant,
        left_join: k in TenantWebhookKey,
        on: k.tenant_id == t.id,
        where: is_nil(k.tenant_id),
        select: %{id: t.id, key: t.key}
      )

    missing
    |> repo.stream(@private)
    |> Enum.reduce_while(:ok, fn tenant, :ok ->
      case provision(ctx, tenant) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  def provision(ctx, tenant) do
    repo = ctx[:repo]
    {public, private} = generate()
    row = %TenantWebhookKey{tenant_id: tenant.id, version: 1, public_keys: [public]}

    with {:ok, sealed} <- encrypt(ctx, tenant.key, row, [private]),
         {:ok, _} <- repo.insert(sealed, @private) do
      :ok
    end
  end

  def verification(ctx, tenant) do
    repo = ctx[:repo]

    case repo.one(from(k in owned(tenant), select: map(k, [:version, :public_keys])), @private) do
      nil -> {:error, :not_found}
      info -> {:ok, info}
    end
  end

  def sign(ctx, tenant, row, endpoint, id, body, timestamp) do
    with {:ok, seeds} <- decrypt(ctx, tenant, row) do
      DataRequestSignature.headers(endpoint, id, body, seeds, timestamp)
    end
  end

  def rotate(ctx, tenant, version), do: change(ctx, tenant, version, :rotate)
  def retire_previous(ctx, tenant, version), do: change(ctx, tenant, version, :retire)

  defp change(ctx, tenant, version, operation) do
    repo = ctx[:repo]

    repo.transact(
      fn ->
        with %TenantWebhookKey{} = row <- repo.one(lock(owned(tenant), "FOR UPDATE"), @private),
             true <- allowed?(operation, row.version == version, length(row.public_keys)),
             {:ok, [current | _]} <- decrypt(ctx, tenant, row),
             {public, seeds} = update_keys(operation, hd(row.public_keys), current),
             next = %{row | version: row.version + 1, public_keys: public},
             {:ok, sealed} <- encrypt(ctx, tenant, next, seeds),
             attrs = Map.take(sealed, update_fields(operation)),
             {:ok, _} <- repo.update(Ecto.Changeset.change(row, attrs), @private) do
          {:ok, Map.take(next, [:version, :public_keys])}
        else
          nil -> {:error, :not_found}
          false -> {:error, :destination_conflict}
          {:error, _} = error -> error
        end
      end,
      @private
    )
  end

  defp update_keys(:rotate, previous, seed) do
    {public, private} = generate()
    {[public, previous], [private, seed]}
  end

  defp update_keys(:retire, public, seed), do: {[public], [seed]}

  @doc false
  def allowed?(_, false, _), do: false
  def allowed?(:rotate, true, 1), do: true
  def allowed?(:retire, true, 2), do: true
  def allowed?(_, _, _), do: false

  @doc false
  def update_fields(:reencrypt), do: [:key_id, :ciphertext]

  def update_fields(action) when action in [:rotate, :retire],
    do: [:public_keys, :version, :key_id, :ciphertext]

  @doc "Change only the installation encryption key without rotating the signing pair."
  def reencrypt(ctx, size) when is_integer(size) and size in 1..500 do
    repo = ctx[:repo]

    with {:ok, id, _} <- CredentialKeyring.current(ctx[:keyring]) do
      old = from(k in TenantWebhookKey, where: k.key_id != ^id)

      batch =
        from(k in old,
          join: t in assoc(k, :tenant),
          order_by: k.tenant_id,
          limit: ^size,
          lock: fragment("FOR UPDATE OF ? SKIP LOCKED", k),
          select: {t.key, k}
        )

      remaining = from(k in old, group_by: k.key_id, select: {k.key_id, count(k.tenant_id)})

      repo.transaction(
        fn ->
          rows = repo.all(batch, @private)
          Enum.each(rows, &reencrypt_row(ctx, &1))

          %{
            processed: length(rows),
            current_key_id: id,
            remaining_by_key: Map.new(repo.all(remaining, @private))
          }
        end,
        @private
      )
    end
  end

  def reencrypt(_, _), do: {:error, :invalid_reencryption_batch_size}

  defp reencrypt_row(ctx, {tenant, row}) do
    repo = ctx[:repo]

    with {:ok, seeds} <- decrypt(ctx, tenant, row),
         {:ok, sealed} <- encrypt(ctx, tenant, row, seeds),
         attrs = Map.take(sealed, update_fields(:reencrypt)),
         {:ok, _} <- repo.update(Ecto.Changeset.change(row, attrs), @private) do
      :ok
    else
      {:error, %Ecto.Changeset{}} -> repo.rollback(:webhook_key_write_failed)
      {:error, reason} -> repo.rollback(reason)
    end
  end

  defp owned(tenant) do
    from(k in TenantWebhookKey, join: t in assoc(k, :tenant), where: t.key == ^tenant)
  end

  defp generate do
    {public, seed} = :crypto.generate_key(:eddsa, :ed25519)
    {"whpk_" <> Base.encode64(public), seed}
  end

  @doc false
  def identity(tenant, row) do
    %ProviderCredential{
      id: Integer.to_string(row.tenant_id),
      tenant_key: tenant,
      provider: "tenant_webhook",
      auth_kind: "ed25519",
      name: JSON.encode!(row.public_keys),
      version: row.version
    }
  end

  defp encrypt(ctx, tenant, row, seeds) do
    keys = Enum.map(seeds, &Base.encode64/1)

    with {:ok, key_id, ciphertext} <-
           CredentialCipher.encrypt(ctx[:keyring], identity(tenant, row), %{"seeds" => keys}) do
      {:ok, %{row | key_id: key_id, ciphertext: ciphertext}}
    end
  end

  defp decrypt(ctx, tenant, row) do
    with {:ok, %{"seeds" => encoded}} when is_list(encoded) <-
           CredentialCipher.decrypt(
             ctx[:keyring],
             identity(tenant, row),
             row.key_id,
             row.ciphertext
           ),
         true <- length(encoded) == length(row.public_keys),
         seeds =
           for(
             key when is_binary(key) <- encoded,
             {:ok, <<seed::binary-size(32)>>} <- [Base.decode64(key)],
             do: seed
           ),
         true <- length(seeds) == length(encoded) do
      {:ok, seeds}
    else
      {:error, _} = error -> error
      _ -> {:error, :provider_credential_unreadable}
    end
  end
end
