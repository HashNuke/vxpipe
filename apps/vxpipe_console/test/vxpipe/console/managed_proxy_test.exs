defmodule Vxpipe.Console.ManagedProxyTest do
  use ExUnit.Case, async: false

  alias Vxpipe.Console.{ClientAddress, OperatorTraffic, TrustedProxyScheme}

  @peer {100, 64, 0, 3}
  @host "voice.example.test"
  @headers [
    {"x-forwarded-proto", "https"},
    {"x-real-ip", "203.0.113.8"},
    {"x-forwarded-for", "198.51.100.1"}
  ]

  setup do
    previous = Application.get_env(:vxpipe_console, :managed_proxy_host)
    Application.put_env(:vxpipe_console, :managed_proxy_host, @host)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:vxpipe_console, :managed_proxy_host, previous),
        else: Application.delete_env(:vxpipe_console, :managed_proxy_host)
    end)
  end

  test "managed HTTPS applies to the public host, WebSockets and throttling" do
    conn = connection(@host, @headers)
    assert %{scheme: :https, port: 443} = TrustedProxyScheme.call(conn, [])
    assert ClientAddress.for_throttling(conn) == "203.0.113.8"
    assert secure_socket?(@host, @headers)
  end

  test "mismatched hosts, ambiguous forwarding and invalid client addresses fail closed" do
    for {host, headers} <- [
          {"other.example.test", @headers},
          {@host, [{"x-forwarded-proto", "https"}]},
          {@host, [{"x-forwarded-proto", "http"} | @headers]},
          {@host, [{"x-real-ip", "203.0.113.1"} | @headers]},
          {@host, [{"x-forwarded-proto", "https"}, {"x-real-ip", "invalid"}]}
        ] do
      conn = connection(host, headers)
      assert TrustedProxyScheme.call(conn, []).scheme == :http
      assert ClientAddress.for_throttling(conn) == "100.64.0.3"
      refute secure_socket?(host, headers)
    end
  end

  test "the default rejects identical headers from outside loopback" do
    Application.delete_env(:vxpipe_console, :managed_proxy_host)
    refute secure_socket?(@host, @headers)
  end

  defp connection(host, headers),
    do: %Plug.Conn{scheme: :http, remote_ip: @peer, host: host, req_headers: headers}

  defp secure_socket?(host, headers),
    do:
      OperatorTraffic.secure_socket?(%{
        uri: URI.parse("http://" <> host),
        peer_data: %{address: @peer},
        x_headers: headers
      })
end
