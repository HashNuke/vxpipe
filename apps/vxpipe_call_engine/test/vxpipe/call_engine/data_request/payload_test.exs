defmodule Vxpipe.CallEngine.DataRequest.PayloadTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.{CallVariables, DataRequestFixture}
  alias Vxpipe.CallEngine.DataRequest.Payload

  setup do
    {server, context, _destination} = DataRequestFixture.data_room()
    {:dispatch, attempt} = CallVariables.request_data(server, context)
    %{attempt: %{attempt | caller_messages: ["Hello", "My reference is C42"]}}
  end

  test "a browser export includes only the pinned publication and the recipient's caller and variables",
       %{attempt: attempt} do
    assert {:ok, bytes} = Payload.encode(attempt, %{response_token: "fixture"})
    assert {:ok, ^bytes} = Payload.encode(attempt, %{response_token: "fixture"})

    assert JSON.decode!(bytes) == %{
             "request_id" => attempt.id,
             "response_token" => "fixture",
             "tenant" => attempt.tenant_id,
             "call_id" => attempt.call_id,
             "agent" => %{"participant_id" => attempt.participant_id},
             "expires_at" => DateTime.to_iso8601(attempt.expires_at),
             "flow" => %{"flow_id" => "support", "name" => "Support", "published_version" => 3},
             "caller" => %{
               "participant_id" => attempt.caller_id,
               "messages" => ["Hello", "My reference is C42"]
             },
             "variables" => %{
               "customer" => %{
                 "revision" => 0,
                 "value" => %{
                   "found" => nil,
                   "id" => "customer-1",
                   "profile" => %{"city" => "Exampleville", "postal_code" => "12345"}
                 }
               },
               "intake" => %{"revision" => 0, "value" => nil}
             }
           }
  end

  test "reported number and display name never include SIP, routing or internal metadata", %{
    attempt: attempt
  } do
    facts = %{
      caller_id_number: "+12025550123",
      caller_id_name: "Example",
      caller_sip_uri: "private",
      incoming_to: "+12025550124",
      messages: ["spoof"]
    }

    assert {:ok, bytes} = Payload.encode(attempt, Map.put(facts, :response_token, "fixture"))

    assert JSON.decode!(bytes)["caller"] == %{
             "participant_id" => attempt.caller_id,
             "messages" => attempt.caller_messages,
             "phone_number" => "+12025550123",
             "name" => "Example"
           }
  end

  test "reported names cannot smuggle routing addresses into caller details", %{attempt: attempt} do
    for name <- [
          "sip:alice@example.org",
          "ALICE <SIPS:alice@example.org>",
          "alice@example.org",
          "   "
        ] do
      facts = %{caller_id_number: "sip:alice@example.org", caller_id_name: name}
      assert {:ok, bytes} = Payload.encode(attempt, Map.put(facts, :response_token, "fixture"))
      caller = JSON.decode!(bytes)["caller"]
      refute Map.has_key?(caller, "name")
      refute Map.has_key?(caller, "phone_number")
    end
  end

  test "missing context and an oversized encoded body fail without a partial export", %{
    attempt: attempt
  } do
    assert {:error, :incomplete_context} = Payload.encode(%{attempt | caller_messages: nil}, %{})
    assert {:error, :incomplete_context} = Payload.encode(%{attempt | variables: nil}, %{})

    assert {:error, :payload_too_large} =
             Payload.encode(%{attempt | caller_messages: [String.duplicate(<<1>>, 60_000)]}, %{
               response_token: "fixture"
             })
  end
end
