defmodule Vxpipe.Gateway.MCP.SessionStoreTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.MCP.SessionStore

  @principal "oauth:11111111-1111-4111-8111-111111111111"
  @other_principal "oauth:22222222-2222-4222-8222-222222222222"
  @version "2025-11-25"
  @other_version "2025-06-18"

  setup do
    %{store: start_supervised!({SessionStore, name: nil})}
  end

  test "open issues unique ids and admit accepts the bound principal", %{store: store} do
    assert {:ok, first} = SessionStore.open(store, @principal, @version, 1)
    assert {:ok, second} = SessionStore.open(store, @principal, @version, 2)
    assert is_binary(first)
    assert is_binary(second)
    refute first == second

    assert {:ok, @version} = SessionStore.admit(store, first, @principal, @version, 3)
    assert {:ok, @version} = SessionStore.admit(store, first, @principal, @version, nil)
  end

  test "named startup answers through its registered name", %{store: _store} do
    name = __MODULE__.Named

    start_supervised!({SessionStore, name: name}, id: name)

    assert {:ok, id} = SessionStore.open(name, @principal, @version, 1)
    assert {:ok, @version} = SessionStore.admit(name, id, @principal, @version, 2)
    assert {:ok, @version} = SessionStore.close(name, id, @principal, @version)
  end

  test "admit is isolated by principal and protocol version", %{store: store} do
    assert {:ok, id} = SessionStore.open(store, @principal, @version, 1)

    assert {:error, :not_found} =
             SessionStore.admit(store, id, @other_principal, @version, 2)

    assert {:error, :not_found} =
             SessionStore.admit(store, id, @other_principal, @other_version, 2)

    assert {:error, :wrong_revision, @version} =
             SessionStore.admit(store, id, @principal, @other_version, 2)

    # Failed attempts do not consume the session or its request budget.
    assert {:ok, @version} = SessionStore.admit(store, id, @principal, @version, 2)
  end

  test "request ids are deduplicated per session, not across sessions", %{store: store} do
    assert {:ok, first} = SessionStore.open(store, @principal, @version, 1)
    assert {:ok, second} = SessionStore.open(store, @principal, @version, 1)

    assert {:error, :duplicate_request_id, @version} =
             SessionStore.admit(store, first, @principal, @version, 1)

    assert {:ok, @version} = SessionStore.admit(store, second, @principal, @version, 2)
    assert {:ok, @version} = SessionStore.admit(store, first, @principal, @version, nil)
  end

  test "close validates the binding and reclaims the session id", %{store: _store} do
    store =
      start_supervised!({SessionStore, name: nil, max_sessions: 1},
        id: System.unique_integer([:positive])
      )

    assert {:ok, id} = SessionStore.open(store, @principal, @version, 1)

    assert {:error, :not_found} = SessionStore.close(store, id, @other_principal, @version)
    assert {:error, :not_found} = SessionStore.close(store, id, @other_principal, @other_version)

    assert {:error, :wrong_revision, @version} =
             SessionStore.close(store, id, @principal, @other_version)

    # The failed closes above must not have removed the session.
    assert {:ok, @version} = SessionStore.admit(store, id, @principal, @version, 2)
    assert {:ok, @version} = SessionStore.close(store, id, @principal, @version)
    assert {:error, :not_found} = SessionStore.admit(store, id, @principal, @version, 3)
    assert {:error, :not_found} = SessionStore.close(store, id, @principal, @version)

    # Storage was reclaimed: a new session fits inside max_sessions: 1.
    assert {:ok, _id} = SessionStore.open(store, @principal, @version, 4)
  end

  test "unknown sessions are not found", %{store: store} do
    assert {:error, :not_found} = SessionStore.admit(store, "missing", @principal, @version, 1)
    assert {:error, :not_found} = SessionStore.close(store, "missing", @principal, @version)
  end

  test "session capacity is bounded and reclaimed on close", %{store: _store} do
    store =
      start_supervised!({SessionStore, name: nil, max_sessions: 2},
        id: System.unique_integer([:positive])
      )

    assert {:ok, first} = SessionStore.open(store, @principal, @version, 1)
    assert {:ok, _second} = SessionStore.open(store, @principal, @version, 2)
    assert {:error, :session_limit} = SessionStore.open(store, @principal, @version, 3)

    assert {:ok, @version} = SessionStore.close(store, first, @principal, @version)
    assert {:ok, _third} = SessionStore.open(store, @principal, @version, 3)
  end

  test "request id capacity is bounded per session", %{store: _store} do
    store =
      start_supervised!({SessionStore, name: nil, max_request_ids: 2},
        id: System.unique_integer([:positive])
      )

    assert {:ok, id} = SessionStore.open(store, @principal, @version, 1)
    assert {:ok, @version} = SessionStore.admit(store, id, @principal, @version, 2)

    assert {:error, :request_id_limit, @version} =
             SessionStore.admit(store, id, @principal, @version, 3)

    # Notifications without a request id still validate the binding.
    assert {:ok, @version} = SessionStore.admit(store, id, @principal, @version, nil)
  end

  test "idle sessions expire on the monotonic clock and reclaim capacity", %{store: _store} do
    clock = start_supervised!({Agent, fn -> 1_000 end})

    store =
      start_supervised!(
        {SessionStore, name: nil, idle_timeout: 500, now_ms: fn -> Agent.get(clock, & &1) end},
        id: System.unique_integer([:positive])
      )

    assert {:ok, first} = SessionStore.open(store, @principal, @version, 1)

    Agent.update(clock, fn _ -> 1_400 end)
    assert {:ok, @version} = SessionStore.admit(store, first, @principal, @version, 2)

    # Last activity was at 1_400; 1_901 is past the 500ms idle window.
    Agent.update(clock, fn _ -> 1_901 end)
    assert {:error, :not_found} = SessionStore.admit(store, first, @principal, @version, 3)
    assert {:error, :not_found} = SessionStore.close(store, first, @principal, @version)

    # Expiry reclaims storage: the store accepts a fresh session.
    assert {:ok, _second} = SessionStore.open(store, @principal, @version, 4)
  end

  test "expiry at capacity admits a new session after the idle window", %{store: _store} do
    clock = start_supervised!({Agent, fn -> 0 end})

    store =
      start_supervised!(
        {SessionStore,
         name: nil, max_sessions: 1, idle_timeout: 100, now_ms: fn -> Agent.get(clock, & &1) end},
        id: System.unique_integer([:positive])
      )

    assert {:ok, _first} = SessionStore.open(store, @principal, @version, 1)
    assert {:error, :session_limit} = SessionStore.open(store, @principal, @version, 2)

    Agent.update(clock, fn _ -> 101 end)
    assert {:ok, _second} = SessionStore.open(store, @principal, @version, 2)
  end

  test "concurrent admits claim each request id exactly once", %{store: store} do
    assert {:ok, id} = SessionStore.open(store, @principal, @version, "seed")

    results =
      1..50
      |> Task.async_stream(
        fn n -> SessionStore.admit(store, id, @principal, @version, n) end,
        max_concurrency: 16,
        timeout: 5_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(results, &(&1 == {:ok, @version}))

    duplicates =
      1..50
      |> Task.async_stream(
        fn n -> SessionStore.admit(store, id, @principal, @version, n) end,
        max_concurrency: 16,
        timeout: 5_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(duplicates, &(&1 == {:error, :duplicate_request_id, @version}))
  end

  test "concurrent admits race the same request id exactly once", %{store: store} do
    assert {:ok, id} = SessionStore.open(store, @principal, @version, "seed")

    results =
      1..20
      |> Task.async_stream(
        fn _ -> SessionStore.admit(store, id, @principal, @version, "race") end,
        max_concurrency: 16,
        timeout: 5_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &(&1 == {:ok, @version})) == 1
    assert Enum.count(results, &(&1 == {:error, :duplicate_request_id, @version})) == 19

    assert {:error, :duplicate_request_id, @version} =
             SessionStore.admit(store, id, @principal, @version, "race")
  end

  test "concurrent opens issue distinct session ids", %{store: _store} do
    store =
      start_supervised!({SessionStore, name: nil, max_sessions: 100},
        id: System.unique_integer([:positive])
      )

    ids =
      1..20
      |> Task.async_stream(
        fn n -> SessionStore.open(store, @principal, @version, n) end,
        max_concurrency: 8,
        timeout: 5_000
      )
      |> Enum.map(fn {:ok, {:ok, id}} -> id end)

    assert length(Enum.uniq(ids)) == 20
  end

  test "process status redacts session bindings", %{store: store} do
    assert {:ok, _id} = SessionStore.open(store, @principal, @version, 1)

    {:status, _pid, {:module, _mod}, info} = :sys.get_status(store)
    assert inspect(info) =~ "redacted"
    refute inspect(info) =~ @principal
  end

  test "admit with nil version recovers negotiated revision atomically", %{store: store} do
    assert {:ok, id} = SessionStore.open(store, @principal, @version, 1)
    assert {:ok, other} = SessionStore.open(store, @principal, @other_version, 1)

    assert {:ok, @version} = SessionStore.admit(store, id, @principal, nil, 2)
    assert {:ok, @other_version} = SessionStore.admit(store, other, @principal, nil, 2)

    # Failed nil-version attempts do not consume budget.
    assert {:error, :not_found} = SessionStore.admit(store, id, @other_principal, nil, 3)
    assert {:ok, @version} = SessionStore.admit(store, id, @principal, nil, 3)

    # Duplicate and saturation still enforce per-session budgets.
    assert {:error, :duplicate_request_id, @version} =
             SessionStore.admit(store, id, @principal, nil, 3)

    assert {:ok, @version} = SessionStore.admit(store, id, @principal, nil, nil)
  end

  test "close with nil version closes the bound session", %{store: _store} do
    store =
      start_supervised!({SessionStore, name: nil}, id: System.unique_integer([:positive]))

    assert {:ok, id} = SessionStore.open(store, @principal, @version, 1)
    assert {:error, :not_found} = SessionStore.close(store, id, @other_principal, nil)
    assert {:ok, @version} = SessionStore.admit(store, id, @principal, @version, 2)
    assert {:ok, @version} = SessionStore.close(store, id, @principal, nil)
    assert {:error, :not_found} = SessionStore.admit(store, id, @principal, @version, 3)
  end

  test "version lookup returns negotiated revision without claiming", %{store: store} do
    assert {:ok, id} = SessionStore.open(store, @principal, @version, 1)
    assert {:ok, @version} = SessionStore.version(store, id, @principal)
    assert {:error, :not_found} = SessionStore.version(store, id, @other_principal)
    assert {:error, :not_found} = SessionStore.version(store, "missing", @principal)

    # Lookup does not consume request budget.
    assert {:ok, @version} = SessionStore.admit(store, id, @principal, @version, 2)
  end

  test "admit and close failures carry the negotiated revision", %{store: store} do
    assert {:ok, id} = SessionStore.open(store, @principal, @other_version, 1)

    assert {:error, :wrong_revision, @other_version} =
             SessionStore.admit(store, id, @principal, @version, 2)

    assert {:ok, @other_version} = SessionStore.admit(store, id, @principal, nil, 2)

    assert {:error, :duplicate_request_id, @other_version} =
             SessionStore.admit(store, id, @principal, nil, 2)

    assert {:error, :wrong_revision, @other_version} =
             SessionStore.close(store, id, @principal, @version)

    assert {:ok, @other_version} = SessionStore.close(store, id, @principal, nil)
  end
end
