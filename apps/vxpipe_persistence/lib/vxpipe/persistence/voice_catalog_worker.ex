defmodule Vxpipe.Persistence.VoiceCatalogWorker do
  @moduledoc "Loads a catalog by opaque key, resolving the current credential at job start."
  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 5,
    unique: [period: :infinity, states: :incomplete]

  import Ecto.Query
  alias Vxpipe.Calls.Repositories
  alias Vxpipe.Persistence.{ProviderCatalogStore, Repo}
  alias Vxpipe.Persistence.Schema.{ProviderCatalog, ProviderCredential, Tenant}
  alias Vxpipe.CallEngine.VoiceCatalog.Snapshot

  def enqueue(key) do
    with {:ok, _} <- Oban.insert(Vxpipe.Persistence.Jobs, new(%{key: key})), do: :ok
  end

  @impl true
  def perform(%{args: %{"key" => "voices:public:rime" = key}}),
    do: sync(Repo, key, :public, fn -> Snapshot.fetch("rime", %{}, []) end)

  def perform(%{args: %{"key" => "voices:cred:" <> id = key}}) do
    query =
      from(p in ProviderCredential,
        left_join: t in Tenant,
        on: t.id == p.tenant_id,
        where: p.public_id == ^id and p.status == "active",
        select: {p.scope, t.key}
      )

    with {scope, tenant} <- Repo.one(query),
         {:ok, repository} <- Repositories.fetch([], :provider_credential_repository),
         owner = if(scope == "platform", do: :platform, else: tenant),
         {:ok, resolved} <- Repositories.call(repository, :resolve_owned, [owner, id]),
         :active <- resolved.credential.status,
         {:cached, :credential} <- Snapshot.policy(resolved.credential.provider) do
      identity = {tenant || "platform", id, resolved.credential.version}

      sync(Repo, key, identity, fn ->
        Snapshot.fetch(resolved.credential.provider, resolved.payload, [])
      end)
    else
      nil -> :ok
      _ -> {:error, :credential_unavailable}
    end
  rescue
    _ -> {:error, :voice_catalog_unavailable}
  end

  def sync(repo, key, identity, fetch) do
    case fetch.() do
      {:ok, voices} ->
        value = Jason.encode!(voices)

        stored =
          if byte_size(value) <= 2_000_000 and length(voices) <= 2000, do: value, else: "null"

        ProviderCatalogStore.put(repo, key, 1, stored, DateTime.utc_now(), identity)

      :over_cap ->
        ProviderCatalogStore.put(repo, key, 1, "null", DateTime.utc_now(), identity)

      {:error, :voice_catalog_rate_limited} ->
        {:snooze, 300}

      {:error, :voice_catalog_credentials_rejected} ->
        invalidate(repo, key, identity)
        :ok

      {:error, _} ->
        {:error, :voice_catalog_unavailable}
    end
  end

  defp invalidate(repo, key, {_, _, version}) do
    repo.delete_all(
      from(c in ProviderCatalog, where: c.key == ^key and c.credential_version == ^version)
    )
  end

  defp invalidate(_, _, :public), do: :ok
end
