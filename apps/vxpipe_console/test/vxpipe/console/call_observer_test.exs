defmodule Vxpipe.Console.CallObserverTest do
  use ExUnit.Case, async: false
  import Phoenix.ChannelTest
  alias Vxpipe.Console.{CallObserverSocket, Test.FakeUserIdentity}
  alias Vxpipe.Calls.{CallDirectorySummary, Tenant}
  @endpoint Vxpipe.Console.Endpoint
  @tenant "tenantkey1234567"
  @id "018f27cb-6f87-7d1c-a61f-8873cb667342"
  @topic "inspection:" <> @tenant <> ":" <> @id

  def subscribe(tenant, call) do
    {pid, ref} = Application.fetch_env!(:vxpipe_console, :test_observer)
    send(pid, {:subscribed, tenant, call})
    {:ok, pid, ref}
  end

  setup do
    ref = make_ref()
    put(:vxpipe_console, :test_observer, {self(), ref})
    put(:vxpipe_console, :call_changes, __MODULE__)
    put(:vxpipe_console, :user_identity_backend, FakeUserIdentity)
    settings = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

    tenant = %Tenant{
      key: @tenant,
      name: "Example",
      timezone: "UTC",
      inserted_at: ~U[2026-09-17 01:00:00Z]
    }

    call = %CallDirectorySummary{
      id: @id,
      flow_id: "flow",
      flow_name: "Delivery",
      flow_revision: 1,
      state: :running,
      created_at: ~U[2026-09-17 01:00:00Z],
      started_at: ~U[2026-09-17 01:00:00Z],
      ended_at: nil,
      terminal_reason: nil,
      archive_state: :unconfirmed
    }

    put(
      :vxpipe_calls,
      Vxpipe.Calls,
      Keyword.put(
        settings,
        :admin_repository,
        {Vxpipe.Console.Test.AdminRepository, {self(), {:ok, {tenant, call}}}}
      )
    )

    session = %{"vxpipe_user_session" => FakeUserIdentity.token()}

    %{
      ref: ref,
      info: %{
        uri: URI.parse("https://localhost"),
        session: session,
        peer_data: %{address: {127, 0, 0, 1}},
        x_headers: []
      }
    }
  end

  test "rejects unauthenticated, carrier-host and out-of-scope subscriptions", %{info: info} do
    assert :error = connect(CallObserverSocket, %{}, connect_info: %{info | session: %{}})
    put(:vxpipe_console, :telephony_host, "phone.example")

    assert :error =
             connect(CallObserverSocket, %{},
               connect_info: %{info | uri: URI.parse("https://phone.example")}
             )

    {:ok, socket} = connect(CallObserverSocket, %{}, connect_info: info)
    assert {:error, _} = subscribe_and_join(socket, "inspection:otherkey12345678:" <> @id)
    assert {:error, _} = subscribe_and_join(socket, @topic <> "a")
    refute_received {:operator_call_context_requested, @tenant, _}
    refute_received {:subscribed, _, _}
  end

  test "coalesces invalidations, rechecks access and stops on revocation", %{ref: ref, info: info} do
    {:ok, socket} = connect(CallObserverSocket, %{}, connect_info: info)
    assert {:ok, _, joined} = subscribe_and_join(socket, @topic)
    assert_received {:subscribed, @tenant, @id}
    change = {:notification, self(), ref, "vxc_#{@tenant}_#{@id}", ""}
    send(joined.channel_pid, change)
    send(joined.channel_pid, change)
    assert_push "changed", %{}, 1000
    refute_push "changed", %{}, 100
    monitor = Process.monitor(joined.channel_pid)
    Application.put_env(:vxpipe_console, :user_identity_backend, __MODULE__)
    send(joined.channel_pid, change)
    assert_receive {:DOWN, ^monitor, :process, _, _}, 1000
    refute_push "changed", %{}
    assert {:error, _} = subscribe_and_join(socket, @topic)
  end

  test "an idle observer loses its subscription when the session is revoked", %{info: info} do
    {:ok, socket} = connect(CallObserverSocket, %{}, connect_info: info)
    {:ok, _, joined} = subscribe_and_join(socket, @topic)
    monitor = Process.monitor(joined.channel_pid)
    Application.put_env(:vxpipe_console, :user_identity_backend, __MODULE__)
    send(joined.channel_pid, :revalidate)
    assert_push "revoked", %{}, 500
    assert_receive {:DOWN, ^monitor, :process, _, _}
  end

  test "rejects public plaintext including untrusted forwarded headers", %{info: info} do
    plain = %{info | uri: URI.parse("http://console.example")}
    assert :error = connect(CallObserverSocket, %{}, connect_info: plain)
    forwarded = %{plain | x_headers: [{"x-forwarded-proto", "https"}]}
    assert {:ok, _} = connect(CallObserverSocket, %{}, connect_info: forwarded)

    assert :error =
             connect(CallObserverSocket, %{},
               connect_info: %{forwarded | peer_data: %{address: {192, 0, 2, 1}}}
             )

    assert {:ok, _} =
             connect(CallObserverSocket, %{},
               connect_info: %{plain | uri: URI.parse("http://localhost")}
             )
  end

  test "temporary authority failure interrupts delivery without reporting revocation", %{
    info: info
  } do
    {:ok, socket} = connect(CallObserverSocket, %{}, connect_info: info)
    {:ok, _, joined} = subscribe_and_join(socket, @topic)
    put(:vxpipe_console, :observer_test_reason, :unavailable)
    Application.put_env(:vxpipe_console, :user_identity_backend, __MODULE__)
    send(joined.channel_pid, :revalidate)
    assert_push "interrupted", %{}, 500
  end

  test "listener termination signals a retry", %{info: info} do
    listener = start_supervised!({Agent, fn -> nil end})
    Application.put_env(:vxpipe_console, :test_observer, {listener, make_ref()})
    {:ok, socket} = connect(CallObserverSocket, %{}, connect_info: info)
    {:ok, _, _} = subscribe_and_join(socket, @topic)
    stop_supervised!(Agent)
    assert_push "interrupted", %{}, 500
  end

  def authenticate(_),
    do: {:error, Application.get_env(:vxpipe_console, :observer_test_reason, :revoked)}

  defp put(app, key, value) do
    old = Application.fetch_env(app, key)

    on_exit({app, key}, fn ->
      case old do
        :error -> Application.delete_env(app, key)
        {:ok, previous} -> Application.put_env(app, key, previous)
      end
    end)

    Application.put_env(app, key, value)
  end
end
