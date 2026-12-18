defmodule Vxpipe.Gateway.Telephony.SIP.DiagnosticInvitationTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.Telephony.ConfiguredService
  alias Vxpipe.Gateway.Telephony.SIP.{Incoming, SDP, SecureMedia}
  alias Vxpipe.Gateway.Telephony.SIP.Asterisk.Server

  @host "pbx.example.test"
  @id "abcde007-1234-4304-9d43-000000000033"
  @tenant "tenantkey1234567"
  @nonce "abcde007123443049d43000000000033"
  @peer {172, 20, 0, 2}
  @entry %{
    "server" => @host,
    "port" => 5061,
    "ip" => "172.20.0.2",
    "bind" => "172.20.0.1",
    "ca_file" => "/example/ca.crt",
    "media_ports" => [28000, 28019],
    "remote_media_ports" => [18000, 18100],
    "diagnostic_caller" => "1001"
  }

  def handle_event(pid, service, event, _) do
    send(pid, {:incoming, event, Incoming.diagnostic_nonce(service.identity, event)})
    :ok
  end

  setup do
    options = [
      provider: :asterisk,
      connection_type: :sip,
      provider_connection_id: @id,
      id: "asterisk_" <> @id,
      scope: {:tenant, @tenant},
      ingress_key: "local"
    ]

    {:ok, service} = ConfiguredService.new(options)
    {:ok, policy} = Server.lookup(Server.parse!([@entry]), @host, 5061)

    config =
      Map.merge(policy, %{
        service: service,
        ingress: {__MODULE__, self()},
        provider: :asterisk,
        username: "library",
        numbers: ["2001"]
      })

    admission = %{
      transport: :tls,
      verified_identity: @host,
      target: "sip:library@172.20.0.1;transport=tls",
      reported_from: ~s("vxdiag-#{@nonce}" <sip:1001@pbx.example.test>),
      deadline: 100,
      offer: {"application/sdp", SDP.description(@peer, 18000, 101, SecureMedia.key())}
    }

    %{config: config, admission: admission}
  end

  test "a PBX-assigned nonce belongs to the exact authenticated attempt and stays out of the call event",
       %{config: config, admission: admission} do
    assert {:ok, incoming} = Incoming.new(config, :invite, admission)
    assert {:ok, _task} = Incoming.admit(config, incoming, "attempt")
    assert_receive {:incoming, event, {:ok, @nonce}}
    assert event.from == "1001"
    assert event.caller_id_name == nil
    refute :erlang.term_to_binary(event) =~ @nonce

    for identity <- [
          %{config.service.identity | scope: {:tenant, "other"}},
          %{config.service.identity | ingress_key: "other"}
        ] do
      refute match?({:ok, _}, Incoming.diagnostic_nonce(identity, event))
    end

    refute match?(
             {:ok, _},
             Incoming.diagnostic_nonce(config.service.identity, %{
               event
               | remote_attempt_id: "other"
             })
           )
  end

  test "a reserved diagnostic endpoint fails closed without a verified route", %{
    config: config,
    admission: admission
  } do
    for attempt <- [
          %{admission | reported_from: "<sip:1001@pbx.example.test>"},
          %{admission | reported_from: ~s("vxdiag-bad" <sip:1001@pbx.example.test>)},
          %{admission | reported_from: ~s("vxdiag-#{@nonce}" <sip:1002@pbx.example.test>)},
          %{admission | verified_identity: "other"}
        ] do
      assert {:error, :unsupported_invitation} = Incoming.new(config, :invite, attempt)
    end

    assert {:error, :unsupported_invitation} =
             Incoming.new(%{config | diagnostic_caller: nil}, :invite, admission)

    ordinary = %{admission | reported_from: "<sip:1002@pbx.example.test>"}
    assert {:ok, incoming} = Incoming.new(config, :invite, ordinary)
    assert {:ok, _task} = Incoming.admit(config, incoming, "normal")
    assert_receive {:incoming, _, :ordinary}
  end
end
