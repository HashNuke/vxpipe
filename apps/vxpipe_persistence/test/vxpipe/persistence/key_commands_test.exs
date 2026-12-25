defmodule Vxpipe.Persistence.KeyCommandsTest do
  use Vxpipe.Persistence.DataCase, async: false
  alias Vxpipe.Persistence.{InstallationKey, InstallationKeyStore, KeyCommands, TenantWebhookKeys}
  alias Vxpipe.Persistence.Schema.Tenant

  setup do
    {:ok, root} = InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32)))
    {:ok, ring} = InstallationKeyStore.initialize(Repo, root)
    tenant = Repo.insert!(%Tenant{key: "installationtest", name: "test"})
    :ok = TenantWebhookKeys.provision([repo: Repo, keyring: ring], tenant)
    %{root: root, ring: ring}
  end

  test "operators can verify, preview, rotate, drain and retire without exporting material", c do
    run = &KeyCommands.execute(Repo, c.root, &1)
    old = c.ring.current_key_id
    assert {:ok, %{active: ^old, keys: [^old]} = status} = run.(["status"])
    assert status.counts["tenant_webhook_keys"] == %{old => 1}
    refute inspect(status) =~ inspect(c.root.bytes)
    refute inspect(status) =~ inspect(Map.fetch!(c.ring.keys, old))
    assert {:ok, %{verified: true}} = run.(["verify"])
    assert {:ok, %{active: next}} = run.(["rotate", old])
    assert next != old
    assert {:error, :stale_key_id} = run.(["rotate", old])
    assert {:ok, %{counts: counts}} = run.(["reencrypt", "--dry-run"])
    assert counts == status.counts
    assert {:error, :key_in_use} = run.(["retire", old])
    assert {:ok, %{processed: 1}} = run.(["reencrypt", "1"])
    assert {:ok, %{processed: 0}} = run.(["reencrypt", "1"])
    assert {:ok, %{processed: 0}} = run.(["prune", "1"])
    assert {:ok, %{keys: [^next]}} = run.(["retire", old])
    assert {:ok, %{verified: true}} = run.(["verify"])
  end

  test "invalid commands never echo arguments or change keys", c do
    for args <- [
          [],
          ["rotate"],
          ["status", "sensitive"],
          ["reencrypt", "501"],
          ["prune", "0"],
          ["retire", "--key", "sensitive"]
        ] do
      assert {:error, :usage} = KeyCommands.execute(Repo, c.root, args)
    end

    assert {:ok, ring} = InstallationKeyStore.load(Repo, c.root)
    assert ring == c.ring
  end
end
