defmodule Vxpipe.CallEngine.Flow.AsteriskConnectionTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Flow.ConnectionIntent
  alias Vxpipe.CallEngine.Telephony.{OutboundLegRequest, ServiceReference}

  @id "ba8bf3c6-824b-42ca-86c7-b89d6be83624"
  @service "asterisk_" <> @id

  test "an incoming account has no dial string and PBX transfers require fixed extensions" do
    account = %{service: @service, connection_type: "sip", sip_credential_id: @id}
    receive_call = Map.merge(account, %{mode: "receive", admission: "start_call"})
    dial = Map.merge(account, %{mode: "dial", admission: "transfer", number: "1001"})

    assert {:ok, %{number: nil}} = ConnectionIntent.new(receive_call, [])
    assert {:ok, %{number: "1001"}} = ConnectionIntent.new(dial, [])

    for invalid <- [
          Map.delete(receive_call, :connection_type),
          Map.delete(receive_call, :sip_credential_id),
          %{receive_call | admission: "transfer"},
          Map.put(receive_call, :number, "+15555555555"),
          Map.put(dial, :caller_id, %{type: "incoming_number"}),
          %{dial | admission: "start_call"},
          %{dial | number: "sip:user@remote"},
          %{dial | number: "+15555555555"},
          %{dial | sip_credential_id: "aa8bf3c6-824b-42ca-86c7-b89d6be83624"}
        ] do
      assert {:error, _} = ConnectionIntent.new(invalid, [])
    end

    assert {:error, _} =
             ConnectionIntent.new(%{dial | admission: "start_call"}, [], outgoing_callee?: true)
  end

  test "a 36-character custom carrier suffix is not a PBX registration" do
    service = "asterisk_" <> String.duplicate("x", 36)

    carrier = %{
      service: service,
      mode: "receive",
      admission: "start_call",
      number: "+15555555555"
    }

    assert {:ok, _} = ConnectionIntent.new(carrier, [])

    request = %OutboundLegRequest{
      tenant_id: "tenant",
      actor_id: "agent",
      call_id: "call",
      room_id: "room",
      incarnation_id: "instance",
      participant_id: "human",
      service_id: service,
      from: "+15555555555",
      to: "+15555555554"
    }

    assert OutboundLegRequest.valid?(request)
  end

  test "a PBX transfer uses the exact pinned local account and tenant" do
    reference = %ServiceReference{
      tenant_id: "tenant",
      service_id: @id,
      name: @service,
      provider: "asterisk",
      provider_connection_id: @id,
      credential_id: @id,
      connection_type: "sip"
    }

    request = %OutboundLegRequest{
      tenant_id: "tenant",
      actor_id: "actor",
      call_id: "call",
      room_id: "room",
      incarnation_id: "instance",
      participant_id: "human",
      service_id: @service,
      service_reference: reference,
      from: @id,
      to: "1001"
    }

    assert OutboundLegRequest.valid?(request)
    assert OutboundLegRequest.valid?(%{request | ring_timeout_ms: 20_000})
    refute OutboundLegRequest.valid?(%{request | tenant_id: "other"})
    refute OutboundLegRequest.valid?(%{request | from: "1001"})
    refute OutboundLegRequest.valid?(%{request | to: "1001@outside"})
    refute OutboundLegRequest.valid?(%{request | from: "+15555555555", to: "+15555555554"})
  end
end
