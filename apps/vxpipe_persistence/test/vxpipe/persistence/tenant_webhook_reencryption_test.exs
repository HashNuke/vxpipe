defmodule Vxpipe.Persistence.TenantWebhookReencryptionTest do
  use Vxpipe.Persistence.DataCase, async: false
  import ExUnit.CaptureIO

  alias Mix.Tasks.Vxpipe.WebhookKey.Reencrypt
  alias Vxpipe.Persistence.{CredentialKeyring, DataDestinationStore, TenantWebhookKeys}
  alias Vxpipe.Persistence.Schema.{Tenant, TenantWebhookKey}

  setup do
    # The command scans the whole installation. Isolate its fixtures in this sandbox.
    Repo.delete_all(TenantWebhookKey)

    keys = Map.new(["old", "new"], &{&1, :crypto.strong_rand_bytes(32)})
    {:ok, old} = CredentialKeyring.new("old", Map.take(keys, ["old"]))
    {:ok, both} = CredentialKeyring.new("new", keys)
    {:ok, new} = CredentialKeyring.new("new", Map.take(keys, ["new"]))
    original = Application.fetch_env!(:vxpipe_persistence, :webhook_keyring)
    shell = Mix.shell()
    Mix.shell(Mix.Shell.IO)
    Application.put_env(:vxpipe_persistence, :webhook_keyring, both)

    on_exit(fn ->
      Application.put_env(:vxpipe_persistence, :webhook_keyring, original)
      Mix.shell(shell)
    end)

    old_ctx = [repo: Repo, keyring: old]

    [first, second] =
      for key <- ["AAAAAAAAAAAAAAAA", "BBBBBBBBBBBBBBBB"] do
        tenant = Repo.insert!(%Tenant{key: key, name: "Library"})
        :ok = TenantWebhookKeys.provision(old_ctx, tenant)
        tenant
      end

    %{first: first, second: second, old: old_ctx, new: [repo: Repo, keyring: new]}
  end

  test "bounded installation key changes preserve both signing keys, version and endpoint", c do
    {:ok, _} = DataDestinationStore.create(c.old, c.first.key, "https://example.com/crm")
    {:ok, pin} = DataDestinationStore.resolve(c.old, c.first.key, "https://example.com/crm")

    {:ok, %{version: 2, public_keys: [_, _]} = info} =
      TenantWebhookKeys.rotate(c.old, c.first.key, 1)

    {:ok, headers} = sign(c.old, pin)

    assert batch(["--batch-size", "1"]) == %{
             "processed" => 1,
             "current_key_id" => "new",
             "remaining_by_key" => %{"old" => 1}
           }

    assert %{"processed" => 1, "remaining_by_key" => remaining} = batch([])
    assert remaining == %{}
    assert %{"processed" => 0} = batch([])
    assert {:ok, ^info} = TenantWebhookKeys.verification(c.new, c.first.key)

    assert {:ok, ^pin} =
             DataDestinationStore.resolve(c.new, c.first.key, "https://example.com/crm")

    assert {:ok, ^headers} = sign(c.new, pin)
    assert {:error, :credential_key_unavailable} = sign(c.old, pin)
    assert {:ok, _} = TenantWebhookKeys.retire_previous(c.new, c.first.key, info.version)
  end

  test "a corrupted record rolls back the entire batch and malformed arguments are never echoed",
       c do
    for args <- [["--batch-size", "501"], ["--batch-size", "0"], ["--private", "marker"]] do
      error = assert_raise Mix.Error, fn -> Reencrypt.run(args) end
      refute Exception.message(error) =~ "marker"
    end

    Repo.get!(TenantWebhookKey, c.second.id)
    |> Ecto.Changeset.change(ciphertext: <<0>>)
    |> Repo.update!()

    assert {:error, :provider_credential_unreadable} =
             TenantWebhookKeys.reencrypt(TenantWebhookKeys.configured(Repo), 50)

    assert Repo.get!(TenantWebhookKey, c.first.id).key_id == "old"
  end

  defp batch(args), do: capture_io(fn -> Reencrypt.run(args) end) |> JSON.decode!()

  defp sign(ctx, pin) do
    DataDestinationStore.sign_delivery(
      ctx,
      pin,
      "84c6848e-dab5-4807-92e2-d38fb3b41cdb",
      "{}",
      1_780_924_201
    )
  end
end
