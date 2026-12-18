defmodule Vxpipe.Console.EndpointTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest

  require Phoenix.ChannelTest

  alias Vxpipe.Console.{DiagnosticsSocket, LiveReloadSocket}
  alias Vxpipe.Console.Test.FakeUserIdentity
  alias Vxpipe.Gateway.HTTP

  @endpoint Vxpipe.Console.Endpoint

  setup do
    original_backend = Application.get_env(:vxpipe_console, :user_identity_backend)

    on_exit(fn ->
      if original_backend,
        do: Application.put_env(:vxpipe_console, :user_identity_backend, original_backend),
        else: Application.delete_env(:vxpipe_console, :user_identity_backend)
    end)

    Application.put_env(:vxpipe_console, :user_identity_backend, FakeUserIdentity)
    :ok
  end

  test "retired Playground pages return not found with or without a session" do
    for path <- ["/admin/samples/pipecat-console", "/admin/samples/transfer"] do
      assert response(get(authenticated_conn(), path), 404)
      assert response(get(build_conn(), "https://localhost" <> path), 404)
    end
  end

  test "serves mounted gateway routes through the Console endpoint" do
    assert response(get(build_conn(), "/"), 404)

    gateway_conn = get(build_conn(), "/healthz")

    assert response(gateway_conn, 200) == "ok"
    assert Process.whereis(HTTP.Supervisor) == nil
    assert is_pid(Process.whereis(Vxpipe.Gateway.SessionSupervisor))
    assert is_pid(Process.whereis(Vxpipe.Gateway.WebRTC.ConnectionSupervisor))
  end

  test "mounted gateway API paths do not fall through to console routing" do
    conn = get(build_conn(), "/api/not-a-route")

    assert response(conn, 404) == "not found"
  end

  test "returns not found when the durable trusted sample is disabled" do
    conn = post(authenticated_conn(), "/admin/samples/calls", %{})

    assert %{"error" => %{"code" => "durable_sample_disabled"}} = json_response(conn, 404)
  end

  test "diagnostics are disabled by default" do
    conn = get(build_conn(), "/admin/diagnostics")

    assert response(conn, 404) == "not found"
  end

  test "diagnostic subscriptions fail closed unless diagnostics are enabled" do
    original = Application.fetch_env!(:vxpipe_console, :diagnostics)

    on_exit(fn -> Application.put_env(:vxpipe_console, :diagnostics, original) end)

    Application.put_env(:vxpipe_console, :diagnostics, Keyword.put(original, :enabled, false))

    assert :error = Phoenix.ChannelTest.connect(DiagnosticsSocket, %{})

    Application.put_env(:vxpipe_console, :diagnostics, Keyword.put(original, :enabled, true))

    assert :error = Phoenix.ChannelTest.connect(DiagnosticsSocket, %{})

    session = Plug.Conn.get_session(authenticated_conn())

    assert {:ok, %Phoenix.Socket{}} =
             Phoenix.ChannelTest.connect(DiagnosticsSocket, %{},
               connect_info: %{session: session}
             )

    original_host = Application.get_env(:vxpipe_console, :telephony_host, :missing)
    Application.put_env(:vxpipe_console, :telephony_host, "calls.example.test")

    on_exit(fn ->
      case original_host do
        :missing -> Application.delete_env(:vxpipe_console, :telephony_host)
        value -> Application.put_env(:vxpipe_console, :telephony_host, value)
      end
    end)

    assert :error =
             Phoenix.ChannelTest.connect(DiagnosticsSocket, %{},
               connect_info: %{
                 session: session,
                 uri: URI.parse("https://calls.example.test/admin/diagnostics/live")
               }
             )

    assert {:ok, %Phoenix.Socket{}} =
             Phoenix.ChannelTest.connect(LiveReloadSocket, %{},
               connect_info: %{uri: URI.parse("https://localhost/phoenix/live_reload/socket")}
             )

    assert :error =
             Phoenix.ChannelTest.connect(LiveReloadSocket, %{},
               connect_info: %{
                 uri: URI.parse("https://calls.example.test/phoenix/live_reload/socket")
               }
             )

    assert Enum.any?(@endpoint.__sockets__(), fn
             {"/admin/diagnostics/live", DiagnosticsSocket, _options} -> true
             _socket -> false
           end)

    refute Enum.any?(@endpoint.__sockets__(), fn
             {"/calls/live", _socket, _options} -> true
             _socket -> false
           end)
  end

  test "enabled diagnostics require a named Superadmin session" do
    original = Application.fetch_env!(:vxpipe_console, :diagnostics)

    on_exit(fn -> Application.put_env(:vxpipe_console, :diagnostics, original) end)

    Application.put_env(:vxpipe_console, :diagnostics, enabled: true)

    diagnostics_conn = get(authenticated_conn(), "/admin/diagnostics")
    assert html_response(diagnostics_conn, 200) =~ "Vxpipe diagnostics"

    dashboard_conn = get(authenticated_conn(), "/admin/diagnostics/system")
    dashboard_path = redirected_to(dashboard_conn, 302)
    assert dashboard_path == "/admin/diagnostics/system/home"

    dashboard_page = dashboard_conn |> recycle() |> get(dashboard_path)
    assert html_response(dashboard_page, 200) =~ "Phoenix LiveDashboard"

    assert html_response(get(authenticated_conn(), "/admin/diagnostics"), 200) =~
             "Vxpipe diagnostics"
  end

  defp authenticated_conn(conn \\ build_conn()) do
    %Plug.Conn{} = conn = %{conn | host: "localhost", scheme: :https}

    conn
    |> Plug.Test.init_test_session(%{"vxpipe_user_session" => FakeUserIdentity.token()})
  end
end
