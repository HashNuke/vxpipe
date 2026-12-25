defmodule Vxpipe.Persistence.InstallationKeyStoreTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Persistence.{InstallationKey, InstallationKeyStore, KeyInventory}

  setup do
    {:ok, root} = InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32)))
    %{root: root}
  end

  test "an initialized ring records lifecycle times without changing them on restart", %{
    root: root
  } do
    {:ok, first} = InstallationKeyStore.initialize(Repo, root)

    times = fn ->
      [[created, changed]] =
        Repo.query!("SELECT initialized_at, changed_at FROM installation_keys").rows

      {created, changed}
    end

    assert {%DateTime{} = created, %DateTime{} = changed} = times.()
    {:ok, ^first} = InstallationKeyStore.initialize(Repo, root)
    assert {^created, ^changed} = times.()
    {:ok, _} = InstallationKeyStore.rotate(Repo, root, first.current_key_id)
    assert {^created, %DateTime{} = rotated} = times.()
    assert DateTime.compare(rotated, changed) == :gt
  end

  test "a fresh installation initializes once, authenticates the writer and rejects a different root",
       %{root: root} do
    assert {:ok, ring} = InstallationKeyStore.initialize(Repo, root)
    assert {:ok, ^ring} = InstallationKeyStore.initialize(Repo, root)
    assert {:ok, ^ring} = InstallationKeyStore.load(Repo, root)
    {:ok, wrong} = InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32)))
    assert {:error, :unreadable_keyring} = InstallationKeyStore.initialize(Repo, wrong)
    assert {:ok, ^ring} = InstallationKeyStore.load(Repo, root)
    Repo.query!("UPDATE installation_keys SET revision = revision + 1")
    assert {:error, :unreadable_keyring} = InstallationKeyStore.initialize(Repo, root)
  end

  test "a missing installation row never causes automatic key creation", %{root: root} do
    Repo.query!("DELETE FROM installation_keys")
    assert {:error, :missing_installation_key_state} = InstallationKeyStore.initialize(Repo, root)
  end

  test "a populated installation never receives a replacement keyring", %{root: root} do
    Repo.query!("UPDATE authentication_installations SET bootstrap_mode = 'operator_required'")
    assert {:error, :uninitialized_keyring} = InstallationKeyStore.initialize(Repo, root)
    assert {:error, :uninitialized_keyring} = InstallationKeyStore.load(Repo, root)
  end

  test "the inventory covers all credential key ID columns and installs database guards" do
    rows =
      Repo.query!("""
        SELECT table_name, column_name FROM information_schema.columns
        WHERE table_schema = current_schema() AND column_name IN ('key_id', 'sip_key_id', 'encryption_key_id')
        ORDER BY 1
      """).rows

    assert length(rows) == 7
    assert Enum.sort(KeyInventory.columns()) == rows

    guards =
      Repo.query!("""
        SELECT c.relname FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
        WHERE t.tgname = 'guard_installation_key' AND c.relnamespace = current_schema()::regnamespace
        ORDER BY 1
      """).rows

    assert guards == Enum.map(rows, fn [table, _] -> [table] end)
  end

  test "rotation activates atomically, rejects stale writes and preserves referenced keys", %{
    root: root
  } do
    {:ok, ring} = InstallationKeyStore.initialize(Repo, root)
    old = ring.current_key_id

    tenant =
      Repo.insert!(%Vxpipe.Persistence.Schema.Tenant{key: "installationtest", name: "test"})

    insert = """
      INSERT INTO tenant_webhook_keys (tenant_id, version, public_keys, key_id, ciphertext, inserted_at, updated_at)
      VALUES ($1,1,ARRAY['pub'],$2,'opaque',now(),now())
    """

    Repo.query!(insert, [tenant.id, old])
    assert {:ok, rotated} = InstallationKeyStore.rotate(Repo, root, old)
    assert rotated.current_key_id != old
    assert Map.has_key?(rotated.keys, old)
    assert {:error, :stale_key_id} = InstallationKeyStore.rotate(Repo, root, old)
    assert {:error, :active_key} = InstallationKeyStore.retire(Repo, root, rotated.current_key_id)
    assert {:error, :key_in_use} = InstallationKeyStore.retire(Repo, root, old)
    assert %{"tenant_webhook_keys" => %{^old => 1}} = KeyInventory.counts(Repo)
    Repo.query!("DELETE FROM tenant_webhook_keys")
    assert {:ok, retired} = InstallationKeyStore.retire(Repo, root, old)
    refute Map.has_key?(retired.keys, old)
    assert {:ok, ^retired} = InstallationKeyStore.load(Repo, root)

    assert {:error, %Postgrex.Error{postgres: %{code: :check_violation}}} =
             Repo.query(insert, [tenant.id, old])
  end

  test "populated classification survives cleanup", %{root: root} do
    Repo.query!("DELETE FROM installation_keys")
    Repo.query!("INSERT INTO installation_keys (fresh) VALUES (false)")
    assert {:error, :uninitialized_keyring} = InstallationKeyStore.initialize(Repo, root)
  end

  test "an initialized database cannot revert to uninitialized state", %{root: root} do
    {:ok, _} = InstallationKeyStore.initialize(Repo, root)

    assert {:error, %Postgrex.Error{postgres: %{code: :check_violation}}} =
             Repo.query(
               "UPDATE installation_keys SET revision = 0, active_id = NULL, envelope = NULL"
             )
  end

  test "unrecognized references block every key mutation", %{root: root} do
    {:ok, ring} = InstallationKeyStore.initialize(Repo, root)

    tenant =
      Repo.insert!(%Vxpipe.Persistence.Schema.Tenant{key: "installationtest", name: "test"})

    Repo.query!("ALTER TABLE tenant_webhook_keys DISABLE TRIGGER guard_installation_key")

    Repo.query!(
      """
        INSERT INTO tenant_webhook_keys (tenant_id, version, public_keys, key_id, ciphertext, inserted_at, updated_at)
        VALUES ($1,1,ARRAY['pub'],'missing','opaque',now(),now())
      """,
      [tenant.id]
    )

    Repo.query!("ALTER TABLE tenant_webhook_keys ENABLE TRIGGER guard_installation_key")

    assert {:error, :missing_referenced_key} =
             InstallationKeyStore.rotate(Repo, root, ring.current_key_id)

    assert {:error, :missing_referenced_key} = InstallationKeyStore.retire(Repo, root, "other")
    assert [[1]] = Repo.query!("SELECT revision FROM installation_keys").rows
  end
end
