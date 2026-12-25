defmodule Vxpipe.Persistence.SIPAccountStore do
  @moduledoc "Private tenant PBX accounts. A saved password is bound to the exact login."
  import Ecto.Query
  alias Vxpipe.CallEngine.Telephony.AsteriskAccount
  alias Vxpipe.Calls.{AsteriskService, ProviderCredential, PublicId, SIPAccounts}
  alias Vxpipe.Persistence.{CredentialCipher, ProviderCredentialScope, SIPDirectory}
  alias Vxpipe.Persistence.Schema.SIPAccount

  @private [log: false, telemetry_event: nil]
  @fields [:name, :server, :port, :username, :auth, :extension]
  @public [:public_id, :version, :credential_revision | @fields]

  def run(repo, _context, :active) do
    query = from(a in SIPAccount, join: t in assoc(a, :tenant), select: {t.key, map(a, @public)})
    {:ok, Enum.map(repo.all(query, @private), fn {tenant, row} -> metadata(tenant, row) end)}
  end

  def run(repo, _context, {:list, tenant}) do
    query =
      from(a in SIPAccount,
        join: t in assoc(a, :tenant),
        where: t.key == ^tenant,
        order_by: a.name,
        select: map(a, @public)
      )

    rows = repo.all(query, @private)
    counts = if rows == [], do: %{}, else: SIPDirectory.usage(repo, tenant)
    {:ok, Enum.map(rows, &public(tenant, &1, counts))}
  end

  def run(repo, context, {:resolve, tenant, id}) do
    with {:ok, row} <- fetch(repo, tenant, id),
         {:ok, password} <- decrypt(context, tenant, row) do
      {:ok, struct!(SIPAccounts, Map.put(metadata(tenant, row), :password, password))}
    end
  end

  def run(repo, context, {:save, change}) do
    repo.transact(
      fn ->
        with {:ok, owner} <- ProviderCredentialScope.owner(repo, change.tenant_key, "FOR UPDATE"),
             {:ok, row} <- current(repo, owner, change.id, change.version),
             counts = SIPDirectory.usage(repo, owner.key),
             :ok <- authorize_edit(row, change, counts),
             {:ok, password} <- password(context, row, change),
             {:ok, saved} <- persist(repo, context, row, change, password) do
          {:ok, public(owner.key, saved, counts)}
        end
      end,
      @private
    )
  end

  def run(repo, _context, {:remove, tenant, id, version}) do
    result =
      repo.transact(
        fn ->
          with {:ok, owner} <- ProviderCredentialScope.owner(repo, tenant, "FOR UPDATE"),
               {:ok, row} <- current(repo, owner, id, version),
               0 <- Map.get(SIPDirectory.usage(repo, tenant), id, 0) do
            repo.delete(row, @private)
          else
            count when is_integer(count) -> {:error, :sip_account_in_use}
            error -> error
          end
        end,
        @private
      )

    case result do
      {:ok, _} -> :ok
      error -> error
    end
  end

  def fetch_service(repo, tenant, id) do
    with true <- AsteriskAccount.valid_id?(id),
         {:ok, row} <- fetch(repo, tenant, id) do
      {:ok, AsteriskService.service(tenant, row)}
    else
      _ -> {:error, :telephony_service_not_found}
    end
  end

  def resolve_locked(context, tenant, id) do
    repo = Keyword.fetch!(context, :repo)

    with true <- AsteriskAccount.valid_id?(id),
         {:ok, _owner} <- ProviderCredentialScope.owner(repo, tenant, "FOR SHARE"),
         {:ok, row} <- fetch(repo, tenant, id, :share),
         {:ok, _password} <- decrypt(context, tenant, row),
         snapshot = AsteriskService.snapshot(tenant, row),
         :ok <- Vxpipe.Calls.TelephonyService.validate(snapshot.service) do
      {:ok, snapshot}
    else
      _ -> {:error, :provider_credential_unavailable}
    end
  end

  defp current(_repo, owner, nil, nil),
    do: {:ok, %SIPAccount{tenant_id: owner.id, public_id: PublicId.uuid(), version: 0}}

  defp current(repo, owner, id, version) do
    with {:ok, row} <- fetch(repo, owner.key, id, :update) do
      if row.version == version, do: {:ok, row}, else: {:error, :sip_account_conflict}
    end
  end

  def fetch(repo, tenant, id, mode \\ :read) do
    query =
      from(a in SIPAccount,
        join: t in assoc(a, :tenant),
        where: t.key == ^tenant and a.public_id == ^id
      )

    query =
      case mode do
        :read -> query
        :update -> lock(query, "FOR UPDATE OF s0")
        :share -> lock(query, "FOR SHARE OF s0")
      end

    case repo.one(query, @private) do
      nil -> {:error, :sip_account_not_found}
      row -> {:ok, row}
    end
  end

  defp authorize_edit(row, change, counts) do
    edit_policy(
      AsteriskService.login(row),
      AsteriskService.login(change),
      Map.get(counts, row.public_id, 0),
      is_binary(change.password)
    )
  end

  @doc false
  def edit_policy(login, login, _usage, _replacement?), do: :ok
  def edit_policy(_, _, 0, true), do: :ok
  def edit_policy(_, _, 0, false), do: {:error, :invalid_sip_account}
  def edit_policy(_, _, _, _), do: {:error, :sip_account_in_use}

  defp password(_, _, %{password: password}) when is_binary(password), do: {:ok, password}
  defp password(context, row, change), do: decrypt(context, change.tenant_key, row)

  @doc false
  def next_credential_revision(revision, true), do: revision + 1
  def next_credential_revision(revision, false), do: revision

  defp persist(repo, context, row, change, password) do
    revision = next_credential_revision(row.credential_revision, is_binary(change.password))

    values =
      Map.merge(Map.take(change, @fields), %{
        version: row.version + 1,
        credential_revision: revision
      })

    credential = identity(change.tenant_key, struct!(row, values))

    with {:ok, key, ciphertext} <-
           CredentialCipher.encrypt(context[:keyring], credential, %{"password" => password}) do
      row
      |> Ecto.Changeset.change(Map.merge(values, %{key_id: key, ciphertext: ciphertext}))
      |> Ecto.Changeset.unique_constraint([:tenant_id, :name])
      |> Ecto.Changeset.unique_constraint([:server, :port, :username])
      |> repo.insert_or_update(@private)
      |> case do
        {:error, %{errors: errors}} ->
          if Keyword.has_key?(errors, :server),
            do: {:error, :sip_account_unavailable},
            else: {:error, :sip_account_conflict}

        result ->
          result
      end
    end
  end

  defp decrypt(context, tenant, row) do
    with {:ok, %{"password" => password}} <-
           CredentialCipher.decrypt(
             context[:keyring],
             identity(tenant, row),
             row.key_id,
             row.ciphertext
           ) do
      {:ok, password}
    end
  end

  @doc false
  def identity(tenant, row) do
    %ProviderCredential{
      id: row.public_id,
      version: row.version,
      tenant_key: tenant,
      provider: "asterisk",
      auth_kind: "sip",
      name: JSON.encode!([row.server, row.port, row.username, row.auth])
    }
  end

  defp public(tenant, row, counts) do
    metadata(tenant, row)
    |> Map.drop([:tenant_key, :credential_revision])
    |> Map.put(:flows, Map.get(counts, row.public_id, 0))
  end

  defp metadata(tenant, row) do
    Map.merge(Map.take(row, @fields), %{
      id: row.public_id,
      version: row.version,
      credential_revision: row.credential_revision,
      tenant_key: tenant,
      service: AsteriskAccount.service(row.public_id)
    })
  end
end
