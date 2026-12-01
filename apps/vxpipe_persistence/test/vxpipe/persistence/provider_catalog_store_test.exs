defmodule Vxpipe.Persistence.ProviderCatalogStoreTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Persistence.{ProviderCatalogStore, Repo}

  test "a public row can only be read using its stored format" do
    key = "llm_models:openai"
    assert :ok = ProviderCatalogStore.put(Repo, key, 1, "[]", DateTime.utc_now())
    assert {:ok, %{value: "[]"}} = ProviderCatalogStore.fetch(Repo, key, 1)
    assert :miss = ProviderCatalogStore.fetch(Repo, key, 2)
  end

  test "rechecking identical bytes advances freshness and changed bytes replace the digest" do
    key = "voices:public:rime"
    first = ~U[2026-11-30 00:00:00.000000Z]
    later = DateTime.add(first, 60)
    assert :ok = ProviderCatalogStore.put(Repo, key, 1, "[]", first)
    assert :ok = ProviderCatalogStore.put(Repo, key, 1, "[]", later)
    assert {:ok, row} = ProviderCatalogStore.fetch(Repo, key, 1)
    assert row.digest == :crypto.hash(:sha256, "[]")
    assert row.checked_at == later
    assert :ok = ProviderCatalogStore.put(Repo, key, 2, "[1]", later)
    assert {:ok, %{value: "[1]"}} = ProviderCatalogStore.fetch(Repo, key, 2)
  end

  test "credential rows require the owner, current version and active status, and cascade on deletion" do
    alias Vxpipe.Persistence.Schema.{ProviderCredential, Tenant}
    tenant = Repo.insert!(%Tenant{name: "Owner", key: "1234567890123456"})

    cred =
      Repo.insert!(%ProviderCredential{
        public_id: Ecto.UUID.generate(),
        tenant_id: tenant.id,
        provider: "elevenlabs",
        name: "voices",
        auth_kind: "api_key",
        encrypted_payload: <<0::256>>,
        encryption_key_id: "catalog",
        payload_schema_version: 1,
        version: 1,
        status: "active"
      })

    key = "voices:cred:" <> cred.public_id
    scope = {tenant.key, cred.public_id, 1}
    handler = make_ref()

    :telemetry.attach(
      handler,
      [:vxpipe, :persistence, :repo, :query],
      &__MODULE__.capture_query/4,
      self()
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    assert :ok = ProviderCatalogStore.put(Repo, key, 1, "[]", DateTime.utc_now(), scope)
    assert_received {:statement, "INSERT" <> _}
    refute_received {:statement, _}
    assert {:ok, %{value: "[]"}} = ProviderCatalogStore.fetch(Repo, key, 1, scope)
    assert :miss = ProviderCatalogStore.fetch(Repo, key, 1)
    assert :miss = ProviderCatalogStore.fetch(Repo, key, 1, {"other", cred.public_id, 1})
    rotated = Repo.update!(Ecto.Changeset.change(cred, version: 2))
    assert :miss = ProviderCatalogStore.fetch(Repo, key, 1, scope)
    current = {tenant.key, cred.public_id, 2}
    assert :miss = ProviderCatalogStore.fetch(Repo, key, 1, current)
    assert :ok = ProviderCatalogStore.put(Repo, key, 1, "[1]", DateTime.utc_now(), current)
    revoked = Repo.update!(Ecto.Changeset.change(rotated, status: "revoked"))
    assert :miss = ProviderCatalogStore.fetch(Repo, key, 1, current)
    Repo.delete!(revoked)
    assert Repo.aggregate("provider_catalogs", :count) == 0
  end

  def capture_query(_, _, metadata, pid), do: send(pid, {:statement, metadata.query})
end
