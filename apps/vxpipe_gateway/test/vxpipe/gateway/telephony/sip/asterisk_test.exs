defmodule Vxpipe.Gateway.Telephony.SIP.AsteriskTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.Telephony.ConfiguredService
  alias Vxpipe.Gateway.Telephony.SIP.{Asterisk, Incoming, SDP, SecureMedia}
  alias Vxpipe.Gateway.Telephony.SIP.Asterisk.Server

  @host "pbx.example.test"
  @ip {172, 20, 0, 2}
  @id "abcde007-1234-4304-9d43-000000000001"
  @tenant "tenantkey1234567"
  @entry %{
    "server" => @host,
    "port" => 5061,
    "ip" => "172.20.0.2",
    "bind" => "172.20.0.1",
    "ca_file" => "/example/ca.crt",
    "media_ports" => [28000, 28019],
    "remote_media_ports" => [18000, 18100]
  }

  test "only an exact private TLS endpoint can supply the media and CA policy" do
    servers = Server.parse!([@entry])
    assert {:ok, host} = Server.lookup(servers, @host, 5061)
    assert host.peers == [{@ip, 5061}]
    assert host.remote_media_ips == [@ip]
    assert host.remote_media_ports == 18000..18100
    assert host.media_ports == 28000..28019
    assert host.realm == @host
    assert :error = Server.lookup(servers, @host, 5060)
    assert :error = Server.lookup(servers, "other.test", 5061)
    assert :unreachable = Asterisk.registration_status(@tenant, @id)
    assert_raise ArgumentError, fn -> Server.parse!([@entry, @entry]) end

    assert_raise ArgumentError, fn ->
      Server.parse!([@entry, %{@entry | "server" => "alias.test"}])
    end

    for invalid <- [
          %{"ip" => "127.0.0.1"},
          %{"ip" => "203.0.113.8"},
          %{"bind" => "0.0.0.0"},
          %{"ip" => "169.254.169.254"},
          %{"server" => "172.20.0.2"},
          %{"ca_file" => ""},
          %{"transport" => "udp"},
          %{"remote_media_ports" => [3, 65536]}
        ] do
      assert_raise ArgumentError, fn -> Server.parse!([Map.merge(@entry, invalid)]) end
    end
  end

  test "the account is the stable direct identity for transfer to PBX extensions" do
    options = [
      provider: :asterisk,
      connection_type: :sip,
      provider_connection_id: @id,
      id: "asterisk_" <> @id,
      scope: {:tenant, @tenant},
      ingress_key: "local",
      required_capabilities: [:transfer, :keypad]
    ]

    assert {:ok, service} = ConfiguredService.new(options)
    assert service.transport == :direct
    assert service.outbound_number == nil
    assert service.adapter == Asterisk.Profile
    assert service.adapter_options[:from] == @id
    assert service.adapter_options[:sip_credential_id] == @id

    assert {:error, :invalid_telephony_service_configuration} =
             ConfiguredService.new(Keyword.put(options, :connection_type, :call_control))

    assert {:error, :invalid_telephony_service_configuration} =
             ConfiguredService.new(
               Keyword.merge(options, provider_connection_id: "x", id: "asterisk_x")
             )

    request = %{to: "1002", from: @id, answering_machine_detection: :disabled}

    assert {:error, :sip_trunk_unavailable} =
             service.adapter.dial(service.adapter_options, request)

    for change <- [%{to: "+15550001234"}, %{to: "1002@other"}, %{from: "other"}] do
      assert {:error, :caller_id_rejected} =
               service.adapter.dial(service.adapter_options, Map.merge(request, change))
    end
  end

  test "incoming Asterisk routing ignores reported identities and rejects the wrong authenticated peer" do
    config = %{
      provider: :asterisk,
      domain: @host,
      username: "library",
      transport: :tls,
      media: :srtp,
      numbers: ["2001"],
      remote_media_ips: [@ip],
      remote_media_ports: 18000..18100
    }

    admission = %{
      transport: :tls,
      verified_identity: @host,
      target: "sip:library@172.20.0.1;transport=tls",
      reported_to: "<sip:spoofed@other>",
      reported_from: "<sip:1001@other>",
      deadline: 100,
      offer: {"application/sdp", SDP.description(@ip, 18000, 101, SecureMedia.key())}
    }

    assert {:ok, %{to: "2001", from: "1001"}} = Incoming.new(config, :invite, admission)

    assert {:ok, %{to: @id, from: "anonymous"}} =
             Incoming.new(%{config | numbers: [@id]}, :invite, %{
               admission
               | reported_from: "<sip:blocked@other>"
             })

    assert {:ok, %{from: "+15550102030"}} =
             Incoming.new(config, :invite, %{
               admission
               | reported_from: "<sip:+15550102030@remote>"
             })

    for change <- [
          %{verified_identity: "other"},
          %{transport: :udp},
          %{target: "sip:other@localhost"},
          %{offer: {"application/sdp", SDP.description(@ip, 18000, 101)}}
        ] do
      assert {:error, :unsupported_invitation} =
               Incoming.new(config, :invite, Map.merge(admission, change))
    end
  end
end
