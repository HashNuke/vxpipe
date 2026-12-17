defmodule Vxpipe.Persistence.TenantWebhookKeysTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Calls.Tenant
  alias Vxpipe.Persistence.{CredentialStore, DemoTenantStore, TenantWebhookKeys}
  alias Vxpipe.Persistence.Schema.Tenant, as: StoredTenant
  alias Vxpipe.Persistence.Schema.TenantWebhookKey

  defp tenant(key), do: %Tenant{key: key, name: "Library", inserted_at: DateTime.utc_now()}
  defp context, do: TenantWebhookKeys.configured(Repo)

  test "tenant creation provisions distinct encrypted Ed25519 keys before any webhook exists" do
    for key <- ["AAAAAAAAAAAAAAAA", "BBBBBBBBBBBBBBBB"] do
      assert {:ok, _} = CredentialStore.create_tenant(Repo, tenant(key))
    end

    assert {:ok, %{version: 1, public_keys: [first]} = info} =
             TenantWebhookKeys.verification(context(), "AAAAAAAAAAAAAAAA")

    assert {:ok, %{version: 1, public_keys: [second]}} =
             TenantWebhookKeys.verification(context(), "BBBBBBBBBBBBBBBB")

    assert "whpk_" <> encoded = first
    assert byte_size(Base.decode64!(encoded)) == 32
    refute first == second
    assert Enum.sort(Map.keys(info)) == [:public_keys, :version]
    row = Repo.get!(TenantWebhookKey, Repo.get_by!(StoredTenant, key: "AAAAAAAAAAAAAAAA").id)
    assert is_binary(row.ciphertext) and is_binary(row.key_id)
    refute inspect(row) =~ inspect(row.ciphertext)
  end

  test "initial demo provisioning and bootstrap create keys once, including retries" do
    candidate = tenant("DEMOabcdefgh1234")
    assert {:ok, _} = DemoTenantStore.ensure(Repo, candidate)
    assert {:ok, first} = TenantWebhookKeys.verification(context(), candidate.key)
    assert {:ok, _} = DemoTenantStore.ensure(Repo, candidate)
    assert {:ok, ^first} = TenantWebhookKeys.verification(context(), candidate.key)

    key = %{
      id: Ecto.UUID.generate(),
      name: "fixture",
      digest: :crypto.strong_rand_bytes(32),
      scopes: [:calls],
      revoked_at: nil
    }

    assert {:ok, _} = CredentialStore.bootstrap_tenant(Repo, tenant("BOOTabcdefgh1234"), key)

    assert {:ok, %{public_keys: [_]}} =
             TenantWebhookKeys.verification(context(), "BOOTabcdefgh1234")
  end

  test "existing tenants are provisioned once without changing their public identity" do
    row = Repo.insert!(%StoredTenant{key: "PREVabcdefgh1234", name: "Prior tenant"})
    assert {:ok, :ok} = Repo.transaction(fn -> TenantWebhookKeys.backfill(context()) end)
    assert {:ok, %{public_keys: [_]} = info} = TenantWebhookKeys.verification(context(), row.key)
    assert {:ok, :ok} = Repo.transaction(fn -> TenantWebhookKeys.backfill(context()) end)
    assert {:ok, ^info} = TenantWebhookKeys.verification(context(), row.key)
  end

  test "an unavailable encryption key cannot leave a half-created tenant" do
    original = Application.fetch_env!(:vxpipe_persistence, :webhook_keyring)
    on_exit(fn -> Application.put_env(:vxpipe_persistence, :webhook_keyring, original) end)
    Application.put_env(:vxpipe_persistence, :webhook_keyring, nil)
    candidate = tenant("FAILabcdefgh1234")
    assert {:error, _} = CredentialStore.create_tenant(Repo, candidate)
    refute Repo.get_by(StoredTenant, key: candidate.key)
    assert {:error, _} = DemoTenantStore.ensure(Repo, candidate)
    refute Repo.get_by(StoredTenant, key: candidate.key)
  end
end
