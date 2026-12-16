defmodule Vxpipe.Console.Integration.DataRequestFlowTest do
  use ExUnit.Case, async: false
  import Vxpipe.Console.TestManagedWebCall
  import Vxpipe.Console.TestDataRequestFlow
  alias Vxpipe.Calls
  alias Vxpipe.Persistence.{DataDestinationStore, DataRequestStore, VariableGrants, Repo}

  @moduletag :integration
  @moduletag capture_log: true
  @values Vxpipe.Console.TestDataRequestFlow.values()

  setup do
    configure_flow()
  end

  test "a managed web call delivers only the pinned view and accepts one early response from its own tenant",
       c do
    receiver = receiver(c, c.issued)
    options = Keyword.put(c.options, :flow_id, c.spec)
    {:ok, _} = Calls.save_flow(c.tenant, Map.put(source(), "name", "Unpublished"), options)
    {:ok, draft} = Calls.save_flow(c.tenant, Map.put(source(), "name", "CRM published"), options)
    assert draft.revision == 3
    {:ok, _} = Calls.publish_flow(c.tenant, c.spec, draft.revision, options)
    active = start_call(c)
    {:ok, _} = Calls.publish_flow(c.tenant, c.spec, 1, options)
    {speaker, worker, _headers, raw} = lookup(active)
    body = JSON.decode!(raw)
    id = body["request_id"]
    assert {:ok, %{target: target, receipt: nil}} = DataRequestStore.fetch(Repo, c.pin, id)
    assert target.participant_key == "intake"
    assert target.incarnation_id == active.call.incarnation_id
    assert target.room_id == active.call.room_id
    assert is_binary(target.activation_id)
    assert body["tenant"] == c.tenant
    assert body["call_id"] == active.call.id

    assert body["flow"] == %{
             "flow_id" => c.spec,
             "name" => "CRM published",
             "published_version" => 2
           }

    assert body["agent"] == %{"participant_id" => target.participant_id}
    assert body["caller"]["messages"] == ["Please check"]
    assert Enum.sort(Map.keys(body["caller"])) == ["messages", "participant_id"]

    assert Enum.sort(Map.keys(body)) ==
             ~w(agent call_id caller expires_at flow request_id tenant variables)

    assert {:ok, expiry, _} = DateTime.from_iso8601(body["expires_at"])
    assert DateTime.diff(expiry, DateTime.utc_now()) in 110..120

    assert body["variables"] == %{
             "crm_info" => %{"value" => %{"acquired" => nil}, "revision" => 0},
             "customer" => %{"value" => nil, "revision" => 0}
           }

    assert callback(c, id, c.foreign).status == 404

    for invalid <- [
          Map.delete(@values, "crm_info"),
          put_in(@values, ["crm_info", "acquired"], nil),
          put_in(@values, ["crm_info", "acquired"], "yes"),
          put_in(@values, ["customer", "name"], false)
        ] do
      assert callback(c, id, c.issued, invalid).status == 422
    end

    assert callback(c, id, c.issued, put_in(@values, ["customer", "unknown"], "value")).status ==
             403

    assert {:ok, %{receipt: nil, digest: nil}} = DataRequestStore.fetch(Repo, c.pin, id)
    send(worker, {:deliver, receiver})
    assert_receive {:ack, 204}, 3_000
    assert {:ok, %{receipt: receipt}} = DataRequestStore.fetch(Repo, c.pin, id)

    assert %{global_revision: 1, queued_at: nil, committed_at: %DateTime{}, success: true} =
             receipt

    assert %{status: 202, body: pending} = callback(c, id, c.issued)

    assert %{
             "global_revision" => 1,
             "success" => true,
             "queued_at" => nil,
             "superseded_at" => nil
           } = pending

    assert pending["committed_at"] == DateTime.to_iso8601(receipt.committed_at)
    assert pending["event_id"] == receipt.event_id

    assert callback(c, id, c.issued, put_in(@values, ["crm_info", "acquired"], false)).status ==
             409

    assert callback(c, id, c.issued, put_in(@values, ["customer", "tier"], "silver")).status ==
             409

    resume(speaker, target.participant_id, id)
    assert %{status: 200, body: queued} = callback(c, id, c.issued)
    assert is_binary(queued["queued_at"])
    assert Map.put(queued, "queued_at", nil) == pending
    refute_received {:test_agent_runtime_stream, _, _}
    assert %{status: 200, body: ^queued} = callback(c, id, c.issued)
    finish(c, active)
    assert callback(c, id, c.issued).status == 410
  end

  test "an old callback credential triggers HTTP redelivery under the rotated signing keys", c do
    old_receiver = receiver(c, c.issued)
    active = start_call(c)
    {speaker, worker, headers, raw} = lookup(active)
    id = JSON.decode!(raw)["request_id"]
    assert header(headers, "webhook-id") == id
    assert [first] = String.split(header(headers, "webhook-signature"))
    assert String.starts_with?(first, "v1,")
    {:ok, rotated} = DataDestinationStore.rotate(c.store, c.tenant, c.pin.id)
    assert callback(c, id, c.issued).status == 401
    send(worker, {:deliver, old_receiver})
    assert_receive {:ack, 503}, 3_000
    assert {:ok, %{receipt: nil}} = DataRequestStore.fetch(Repo, c.pin, id)

    receiver = receiver(c, rotated, :rotated)
    assert_receive {:delivery, ^worker, "/crm", next, ^raw}, 3_000
    assert header(next, "webhook-id") == id

    assert String.to_integer(header(next, "webhook-timestamp")) >
             String.to_integer(header(headers, "webhook-timestamp"))

    assert [_, _] = String.split(header(next, "webhook-signature"))
    # The previous verifier still authenticates during overlap. The rotated
    # callback credential is required independently of signature validity.
    assert {:ok, %{status: 503}} =
             Req.post(old_receiver <> "/crm", headers: next, body: raw, retry: false)

    assert {:ok, %{status: 400}} =
             Req.post(receiver <> "/crm", headers: next, body: raw <> " ", retry: false)

    {:ok, old} =
      Calls.DataRequestSignature.headers(
        id,
        raw,
        [rotated.signing_key],
        System.system_time(:second) - 301
      )

    assert {:ok, %{status: 400}} =
             Req.post(receiver <> "/crm", headers: old, body: raw, retry: false)

    assert {:ok, %{receipt: nil}} = DataRequestStore.fetch(Repo, c.pin, id)
    send(worker, {:deliver, receiver})
    assert_receive {:ack, 204}, 3_000

    assert {:ok, %{receipt: %{global_revision: 1}, target: target}} =
             DataRequestStore.fetch(Repo, c.pin, id)

    resume(speaker, target.participant_id, id)
    assert :ok = DataDestinationStore.retire_previous(c.store, c.tenant, c.pin.id)
    assert %{status: 200, body: %{"global_revision" => 1}} = callback(c, id, rotated)
    finish(c, active)
    refute_received {:test_agent_runtime_stream, _, _}
    refute_received {:delivery, _, _, _, _}
  end

  test "a live callback and silent API edit retain exact, separate setter links after hangup",
       c do
    receiver = receiver(c, c.issued)
    active = start_call(c)
    {:ok, principal} = Calls.authenticate_api_key(c.secret, c.options)
    {speaker, worker, _, raw} = lookup(active)
    id = JSON.decode!(raw)["request_id"]
    {:ok, %{target: target}} = DataRequestStore.fetch(Repo, c.pin, id)
    send(worker, {:deliver, receiver})
    assert_receive {:ack, 204}, 3_000
    assert %{status: 202, body: pending} = callback(c, id, c.issued)
    response = pending["event_id"]
    resume(speaker, target.participant_id, id)
    assert %{status: 200, body: %{"event_id" => ^response}} = callback(c, id, c.issued)

    fields = %{"customer" => %{"tier" => "silver"}}
    assert patch(c, active, fields).status == 403

    assert :ok =
             VariableGrants.replace(Repo, c.tenant, principal.api_key_id, c.spec, %{
               "customer" => ["tier"]
             })

    assert patch(c, active, fields, "?live=1").status == 422
    assert patch(c, active, @values).status == 403
    assert %{status: 200, body: edit} = patch(c, active, fields)
    assert edit["global_revision"] == 2
    assert is_binary(edit["committed_at"])
    refute Map.has_key?(edit, "queued_at")
    refute Map.has_key?(edit, "superseded_at")
    api = edit["event_id"]
    assert is_binary(api) and api != response
    assert %{status: 200, body: ^edit} = patch(c, active, fields)
    assert patch(c, active, %{"customer" => %{"tier" => "gold"}}).status == 409
    assert :ok = VariableGrants.replace(Repo, c.tenant, principal.api_key_id, c.spec, %{})
    assert patch(c, active, fields).status == 403

    assert {:ok, live} = Calls.inspect_live_call(principal, active.call.id, c.options)
    assert live.live_variable_revision == 2

    assert [
             %{event_id: ^api, request_id: nil, variable_source: :api, variable_revision: 2},
             %{
               event_id: ^response,
               request_id: ^id,
               variable_source: :data_request,
               success: true,
               variable_revision: 1
             },
             %{variable_revision: 0}
           ] = Enum.filter(live.timeline, &(&1.kind == :variable_snapshot))

    running = details(c, active, principal, 2)
    assert running["call"]["state"] == "running"
    assert_setters(running, response, api)
    refute_receive {:test_agent_runtime_stream, _, _}, 150
    finish(c, active)
    ended = details(c, active, principal, 2)
    assert ended["call"]["state"] == "ended"
    assert_setters(ended, response, api)
    assert ended["variables"] == running["variables"]
  end

  defp assert_setters(details, response, api) do
    assert [
             %{
               "id" => original,
               "value" => %{
                 "variable_update" => %{
                   "event_id" => ^response,
                   "source" => "data_request",
                   "success" => true
                 }
               }
             },
             %{
               "id" => later,
               "value" => %{"variable_update" => %{"event_id" => ^api, "source" => "api"}}
             }
           ] =
             Enum.filter(
               details["timeline"],
               &(&1["value"]["event_kind"] == "call_variables_updated")
             )

    refute original == later
    sections = details["variables"]["value"]["sections"]

    for {section, name, event, item} <- [
          {"crm_info", "acquired", response, original},
          {"crm_info", "customer_id", response, original},
          {"customer", "name", response, original},
          {"customer", "marketing_opt_in", response, original},
          {"customer", "tier", api, later}
        ] do
      assert %{"last_setter" => %{"event_id" => ^event, "conversation_item_id" => ^item}} =
               Enum.find(sections[section]["properties"], &(&1["path"] == [name]))
    end
  end

  defp resume(speaker, participant, id) do
    reply(speaker, participant, "speaker", "OK")
    assert_receive {:test_agent_runtime_stream, model, request}, 8_000

    assert %{
             "event" => "call_variables_updated",
             "data" => %{"request_id" => ^id, "changes" => @values, "success" => true}
           } = JSON.decode!(List.last(request.messages).content)

    reply(model, participant, "listener", nil)
  end
end
