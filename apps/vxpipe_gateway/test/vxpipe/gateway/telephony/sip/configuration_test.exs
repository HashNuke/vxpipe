defmodule Vxpipe.Gateway.Telephony.SIP.ConfigurationTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.Telephony.SIP.Configuration

  @local %{
    "tenant" => "tenantkey1234567",
    "service" => "local",
    "trunk" => "local",
    "domain" => "127.0.0.1",
    "bind" => ["127.0.0.1", 25060],
    "peers" => [["127.0.0.1", 5060]],
    "numbers" => ["+15550001000"],
    "media_ip" => "127.0.0.1",
    "media_ports" => [28000, 28019],
    "remote_media_ips" => ["127.0.0.1"],
    "remote_media_ports" => [1024, 65535]
  }

  test "different ports and trunks cannot duplicate a tenant service child" do
    other = %{
      @local
      | "trunk" => "second",
        "bind" => ["127.0.0.1", 25062],
        "numbers" => ["+15550002000"]
    }

    assert_raise ArgumentError, ~r/overlapping VXPIPE_SIP_TRUNKS/, fn ->
      Configuration.children([@local, other], [])
    end
  end

  test "the Telnyx profile pins TLS, the provider domain and encrypted media" do
    secure =
      Map.merge(@local, %{
        "profile" => "telnyx_tls",
        "domain" => "sip.telnyx.eu",
        "peers" => [["185.246.41.140", 5061]],
        "bind" => ["192.0.2.1", 25061]
      })

    options = Configuration.trunk!(secure)
    assert options[:transport] == :tls
    assert options[:media] == :srtp

    for {field, invalid} <- [
          {"domain", "other.invalid"},
          {"profile", "udp"},
          {"peers", [["185.246.41.140", 5060]]},
          {"password", "forbidden"}
        ] do
      assert_raise ArgumentError, fn -> Configuration.trunk!(Map.put(secure, field, invalid)) end
    end
  end

  test "a local SIP server can use loopback signaling and media" do
    assert Configuration.trunk!(@local)[:ip] == {127, 0, 0, 1}
  end

  test "a programmatically constructed trunk also refuses a public UDP peer" do
    alias Vxpipe.Gateway.Telephony.{ConfiguredService, SIP.Trunk}

    {:ok, service} =
      ConfiguredService.new(
        id: "local",
        ingress_key: "local",
        scope: {:tenant, "tenantkey1234567"},
        provider: :telnyx,
        connection_type: :sip,
        provider_connection_id: "local",
        outbound_number: "+15550001000"
      )

    options =
      Keyword.merge(Configuration.trunk!(@local),
        service: service,
        port: 0,
        peers: [{{192, 0, 2, 2}, 5060}]
      )

    assert {:error, {:insecure_sip_transport, _}} = start_supervised({Trunk, options})

    bound = %{
      service
      | adapter_options: Keyword.put(service.adapter_options, :sip_credential_id, "bound")
    }

    local = Keyword.merge(Configuration.trunk!(@local), service: bound, port: 0)
    assert {:error, {:insecure_sip_transport, _}} = start_supervised({Trunk, local})

    remote =
      Keyword.merge(local,
        transport: :tls,
        media: :srtp,
        domain: "sip.telnyx.eu",
        peers: [{{185, 246, 41, 140}, 5061}]
      )

    assert {:error, {:sip_credentials_unavailable, _}} = start_supervised({Trunk, remote})

    assert {:error, {:insecure_sip_transport, _}} =
             start_supervised({Trunk, Keyword.put(remote, :media, :loopback)})
  end

  test "no cleartext SIP or media endpoint may leave loopback" do
    for {key, value} <- [
          {"bind", ["192.0.2.1", 25060]},
          {"peers", [["127.0.0.1", 5060], ["192.0.2.2", 5060]]},
          {"advertised", ["192.0.2.1", 25060]},
          {"media_ip", "192.0.2.1"},
          {"advertised_media_ip", "192.0.2.1"},
          {"remote_media_ips", ["127.0.0.1", "192.0.2.0/24"]}
        ] do
      assert_raise ArgumentError, fn -> Configuration.trunk!(Map.put(@local, key, value)) end
    end
  end

  test "a Telnyx region derives a consistent TLS identity and ordered registrar pair" do
    cfg =
      @local
      |> Map.drop(["domain", "peers"])
      |> Map.merge(%{"profile" => "telnyx_tls", "region" => "us"})

    opts = Configuration.trunk!(cfg)
    assert opts[:domain] == "sip.telnyx.com"
    assert opts[:peers] == [{{192, 76, 120, 10}, 5061}, {{64, 16, 250, 10}, 5061}]
    assert Configuration.trunk!(Map.delete(cfg, "region"))[:domain] == "sip.telnyx.eu"

    for extra <- [
          %{"region" => "xx"},
          %{"domain" => "sip.telnyx.eu"},
          %{"peers" => [["185.246.41.140", 5061]]},
          %{"peers" => [["192.76.120.10", 5061], ["192.76.120.10", 5061]]}
        ] do
      assert_raise ArgumentError, fn -> Configuration.trunk!(Map.merge(cfg, extra)) end
    end
  end
end
