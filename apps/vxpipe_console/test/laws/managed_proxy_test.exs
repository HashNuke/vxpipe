defmodule Vxpipe.Console.ManagedProxyLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  # Snapshot the default trust boundary with otherwise valid proxy headers.
  @conn %Plug.Conn{
    scheme: :http,
    remote_ip: {100, 64, 0, 3},
    host: "voice.example.test",
    req_headers: [{"x-forwarded-proto", "https"}, {"x-real-ip", "203.0.113.8"}]
  }
  @blocked Vxpipe.Console.TrustedProxyScheme.call(@conn, []).scheme == :http and
             Vxpipe.Console.ClientAddress.for_throttling(@conn) == "100.64.0.3"

  laws "default ingress" do
    law(remote_headers_do_not_grant_trust(), expects: @blocked == true)
  end
end
