defmodule Vxpipe.Persistence.InstallationKeyRuntimeTest do
  use Vxpipe.Persistence.DataCase, async: false
  import ExUnit.CaptureLog

  alias Vxpipe.Persistence.{
    CredentialKeyring,
    InstallationKey,
    InstallationKeyRuntime,
    InstallationKeyStore
  }

  setup do
    start_supervised!({Task.Supervisor, name: InstallationKeyRuntime.Tasks})
    {:ok, root} = InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32)))
    %{root: root}
  end

  test "a managed repository reference follows rotations and never falls back to another ring",
       c do
    assert {:error, :credential_key_unavailable} = CredentialKeyring.current(:managed)
    runtime = start_supervised!({InstallationKeyRuntime, repo: Repo, root: c.root})
    assert {:ok, old, bytes} = CredentialKeyring.current(:managed)
    assert {:ok, ^bytes} = CredentialKeyring.fetch(:managed, old)
    assert {:error, :credential_key_unavailable} = CredentialKeyring.fetch(:managed, "unknown")
    assert {:ok, rotated} = InstallationKeyStore.rotate(Repo, c.root, old)
    id = rotated.current_key_id
    assert {:ok, next} = CredentialKeyring.fetch(:managed, id)
    assert {:ok, ^id, ^next} = CredentialKeyring.current(:managed)
    assert {:ok, ^bytes} = CredentialKeyring.fetch(:managed, old)
    refute inspect(:sys.get_status(runtime)) =~ inspect(bytes)
    refute inspect(:sys.get_status(runtime)) =~ inspect(c.root.bytes)
    assert {:ok, _} = InstallationKeyStore.retire(Repo, c.root, old)
    assert :ok = InstallationKeyRuntime.refresh()
    assert {:error, :credential_key_unavailable} = CredentialKeyring.fetch(:managed, old)
  end

  test "a crash report omits key bytes and restart loads the same ring", c do
    pid = start_supervised!({InstallationKeyRuntime, repo: Repo, root: c.root})
    {:ok, id, key} = CredentialKeyring.current(:managed)
    ref = Process.monitor(pid)

    log =
      capture_log(fn ->
        catch_exit(GenServer.call(pid, :unexpected))
        assert_receive {:DOWN, ^ref, :process, ^pid, _}
        {:ok, supervisor} = ExUnit.fetch_test_supervisor()
        _ = Supervisor.which_children(supervisor)
      end)

    assert log =~ "InstallationKeyRuntime"
    refute log =~ inspect(key)
    refute log =~ inspect(c.root.bytes)
    assert {:ok, ^id, ^key} = CredentialKeyring.current(:managed)
  end

  test "wrong root prevents startup before consumers can read secrets", c do
    {:ok, _} = InstallationKeyStore.initialize(Repo, c.root)
    {:ok, wrong} = InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32)))
    assert {:error, _} = start_supervised({InstallationKeyRuntime, repo: Repo, root: wrong})
    assert {:error, :credential_key_unavailable} = CredentialKeyring.current(:managed)
  end

  test "an unavailable caller checkout does not kill the cache or block cached readers", c do
    pid = start_supervised!({InstallationKeyRuntime, repo: Repo, root: c.root})
    {:ok, id, key} = CredentialKeyring.current(:managed)
    previous = Repo.put_dynamic_repo(Vxpipe.UnavailableTestRepo)

    try do
      assert {:error, :credential_key_unavailable} = InstallationKeyRuntime.refresh()
      assert {:ok, ^id, ^key} = CredentialKeyring.current(:managed)
    after
      Repo.put_dynamic_repo(previous)
    end

    assert :ok = InstallationKeyRuntime.refresh()
    assert Process.whereis(InstallationKeyRuntime) == pid
  end

  test "an explicit refresh cannot claim to publish a transaction-local snapshot", c do
    start_supervised!({InstallationKeyRuntime, repo: Repo, root: c.root})

    assert {:ok, {:error, :uncommitted_keyring}} =
             Repo.transaction(fn -> InstallationKeyRuntime.refresh() end)
  end

  test "a periodic refresh replaces the shared snapshot even without non-transactional callers",
       c do
    runtime = start_supervised!({InstallationKeyRuntime, repo: Repo, root: c.root})
    {:ok, old, _} = CredentialKeyring.current(:managed)
    {:ok, rotated} = InstallationKeyStore.rotate(Repo, c.root, old)
    id = rotated.current_key_id
    worker = GenServer.call(runtime, :refresh_due)
    ref = Process.monitor(worker)
    assert_receive {:DOWN, ^ref, :process, _, _}, 2000
    assert {:ok, ^id, _} = CredentialKeyring.current(:managed)
  end

  test "readers racing to publish share the winning snapshot", c do
    pid = start_supervised!({InstallationKeyRuntime, repo: Repo, root: c.root})
    {:reload, _, _, generation} = GenServer.call(pid, :refresh)
    {:ok, old} = InstallationKeyStore.load(Repo, c.root)
    {:ok, winner} = InstallationKeyStore.rotate(Repo, c.root, old.current_key_id)
    assert :ok = GenServer.call(pid, {:replace, generation, winner})
    assert {:stale, ^winner} = GenServer.call(pid, {:replace, generation, old})
    assert InstallationKeyRuntime.current() == CredentialKeyring.current(winner)
  end
end
