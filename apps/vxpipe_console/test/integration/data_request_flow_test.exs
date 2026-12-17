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

    for inaccessible <- ["", "invalid", "d128b426-bc34-4636-843c-c61a7763b30e", active.call.id] do
      assert callback(c, inaccessible, c.issued).status == 404
    end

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

    # Replay identical values with a different wire representation.
    reordered = """
    { "variables": {
      "customer": {"tier":"gold", "name":"Sam", "marketing_opt_in":false},
      "crm_info": {"customer_id":"C42", "acquired":true}
    }}
    """

    assert JSON.decode!(reordered) == %{"variables" => @values}

    {:ok, replay} =
      Req.post(c.api <> "/api/data-requests/" <> id,
        headers: [
          {"authorization", "Bearer " <> c.issued.callback_token},
          {"content-type", "application/json"}
        ],
        body: reordered,
        retry: false
      )

    assert replay.status == 202
    assert replay.body == pending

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
    assert String.starts_with?(first, "v2a,")

    {:ok, %{version: version}} =
      DataDestinationStore.rotate_signing(c.store, c.tenant, c.issued.version)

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
      DataDestinationStore.sign_delivery(
        c.store,
        c.pin,
        id,
        raw,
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
    assert {:ok, _} = DataDestinationStore.retire_signing(c.store, c.tenant, version)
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

  test "simultaneous conflicting responses commit one full payload and one continuation", c do
    active = start_call(c)
    {speaker, worker, _, raw} = lookup(active)
    send(worker, :acknowledge)
    id = JSON.decode!(raw)["request_id"]
    {:ok, %{target: target}} = DataRequestStore.fetch(Repo, c.pin, id)
    alternate = put_in(@values, ["customer", "tier"], "silver")

    results =
      [@values, alternate, @values, alternate, @values, alternate]
      |> Task.async_stream(fn fields -> {fields, callback(c, id, c.issued, fields)} end,
        max_concurrency: 6,
        timeout: 10_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert %{202 => 3, 409 => 3} =
             Enum.frequencies_by(results, fn {_, response} -> response.status end)

    for {_, %{status: 409, body: body}} <- results do
      assert body == %{"error" => %{"code" => "conflict", "retryable" => false}}
    end

    [{winning, receipt}] =
      for({fields, %{status: 202, body: body}} <- results, do: {fields, body}) |> Enum.uniq()

    assert receipt["global_revision"] == 1
    assert receipt["request_id"] == id
    resume(speaker, target.participant_id, id, winning)
    assert %{status: 200, body: queued} = callback(c, id, c.issued, winning)
    assert Map.put(queued, "queued_at", nil) == receipt
    refute_receive {:test_agent_runtime_stream, _, _}, 150
    assert {:ok, principal} = Calls.authenticate_api_key(c.secret, c.options)
    finish(c, active)
    refute_received {:test_agent_runtime_stream, _, _}
    result = details(c, active, principal, 1)

    assert [update] =
             for(%{"value" => %{"variable_update" => entry}} <- result["timeline"], do: entry)

    assert update["event_id"] == receipt["event_id"]
    tier = winning["customer"]["tier"]
    assert %{"path" => ["tier"], "value" => tier} in update["changes"]["customer"]
  end

  test "only an agent-selected retry opens a new callback ID and rejects the late first response",
       c do
    options = Keyword.put(c.options, :flow_id, c.spec)

    timed =
      put_in(
        source(),
        ["participants", "intake", "tools", "data_request", "settings", "timeout_seconds"],
        3
      )

    {:ok, draft} = Calls.save_flow(c.tenant, timed, options)
    assert draft.validation_errors == []
    {:ok, _} = Calls.publish_flow(c.tenant, c.spec, draft.revision, c.options)
    active = start_call(c)
    {peer, channel} = ready(active)
    before_lookup = System.monotonic_time(:millisecond)
    {speaker, worker, _, raw} = lookup(peer, channel)
    send(worker, :acknowledge)
    first = JSON.decode!(raw)
    id = first["request_id"]
    participant = first["agent"]["participant_id"]
    reply(speaker, participant, "speaker", "OK")
    assert_receive {:test_agent_runtime_stream, model, expired}, 8_000
    assert System.monotonic_time(:millisecond) - before_lookup >= 3_000
    {:ok, expiry, _} = DateTime.from_iso8601(first["expires_at"])
    assert DateTime.diff(DateTime.utc_now(), expiry, :millisecond) >= 0
    event = List.last(expired.messages)
    assert event.origin == :engine

    assert %{
             "event" => "data_request_status",
             "data" => %{
               "request_id" => ^id,
               "outcome" => "timeout",
               "retries_remaining" => 1,
               "retry_eligible" => true
             }
           } = JSON.decode!(event.content)

    refute_received {:delivery, _, _, _, _}
    assert callback(c, id, c.issued).status == 410

    {:ok, tool} =
      Vxpipe.AgentRuntime.ToolCall.new(id: "retry", name: "data_request", arguments: %{})

    {:ok, response} = Vxpipe.AgentRuntime.ModelResponse.new(text: "", tool_calls: [tool])
    send(model, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_agent_runtime_stream, second, result}, 3_000
    assert List.last(result.messages).content =~ ~s("retry":true)
    assert_receive {:delivery, retry, "/crm", headers, next}, 2_000
    send(retry, :acknowledge)
    fresh = JSON.decode!(next)
    new_id = fresh["request_id"]
    assert new_id == header(headers, "webhook-id")
    refute new_id == id
    assert fresh["caller"] == first["caller"]
    assert first["variables"] == fresh["variables"]
    assert callback(c, id, c.issued).status == 410
    assert %{status: 202, body: %{"global_revision" => 1}} = callback(c, new_id, c.issued)
    resume(second, participant, new_id)
    assert %{status: 200, body: %{"request_id" => ^new_id}} = callback(c, new_id, c.issued)
    refute_received {:delivery, _, _, _, _}
    finish(c, active)
  end

  @tag :hangup_race
  test "an authenticated response paused at submission cannot write after hangup", c do
    active = start_call(c)
    {_speaker, worker, _, raw} = lookup(active)
    send(worker, :acknowledge)
    id = JSON.decode!(raw)["request_id"]
    {:ok, principal} = Calls.authenticate_api_key(c.secret, c.options)
    options = Keyword.put(c.options, :variable_writer, __MODULE__)
    observer = self()

    task =
      Task.async(fn ->
        Process.put(:before_patch, observer)

        Calls.respond_to_data_request(
          c.issued.callback_token,
          id,
          %{"variables" => @values},
          options
        )
      end)

    assert_receive {:before_patch, ^id, writer}, 2_000
    finish(c, active)
    send(writer, :release)
    assert Task.await(task) == {:error, :unavailable}
    assert callback(c, id, c.issued).status == 410
    assert {:ok, %{receipt: nil, digest: nil}} = DataRequestStore.fetch(Repo, c.pin, id)
    ended = details(c, active, principal, 0)
    assert ended["call"]["state"] == "ended"
    refute Enum.any?(ended["timeline"], &get_in(&1, ["value", "variable_update"]))
    refute_received {:test_agent_runtime_stream, _, _}
  end

  defdelegate data_request_target(destination, id), to: Vxpipe.CallEngine

  def patch_variables(auth, id, values) do
    send(Process.get(:before_patch), {:before_patch, id, self()})

    receive do
      :release -> Vxpipe.CallEngine.patch_variables(auth, id, values)
    after
      10_000 -> {:error, :barrier_timeout}
    end
  end

  @tag :hangup_race
  test "hangup withdraws a committed response before queue acceptance and retains its write", c do
    active = start_call(c)
    {_speaker, worker, _, raw} = lookup(active)
    send(worker, :acknowledge)
    id = JSON.decode!(raw)["request_id"]
    {:ok, principal} = Calls.authenticate_api_key(c.secret, c.options)

    assert %{status: 202, body: pending} = callback(c, id, c.issued)
    assert pending["global_revision"] == 1
    assert pending["queued_at"] == nil
    assert pending["superseded_at"] == nil
    finish(c, active)
    assert callback(c, id, c.issued).status == 410
    receipt = await_withdrawal(c, id, System.monotonic_time(:millisecond) + 2_000)
    assert receipt.event_id == pending["event_id"]
    assert receipt.queued_at == nil
    assert receipt.global_revision == 1
    assert DateTime.compare(receipt.superseded_at, receipt.committed_at) != :lt
    ended = details(c, active, principal, 1)
    assert ended["call"]["state"] == "ended"

    assert [%{"request_id" => ^id, "success" => true}] =
             for(%{"value" => %{"variable_update" => update}} <- ended["timeline"], do: update)

    refute_received {:test_agent_runtime_stream, _, _}
  end

  defp await_withdrawal(c, id, deadline) do
    {:ok, %{receipt: receipt}} = DataRequestStore.fetch(Repo, c.pin, id)

    if receipt.superseded_at do
      receipt
    else
      assert System.monotonic_time(:millisecond) < deadline, "pending event not withdrawn"

      receive do
      after
        20 -> await_withdrawal(c, id, deadline)
      end
    end
  end

  defp resume(speaker, participant, id, fields \\ @values) do
    reply(speaker, participant, "speaker", "OK")
    assert_receive {:test_agent_runtime_stream, model, request}, 8_000

    assert %{
             "event" => "call_variables_updated",
             "data" => %{"request_id" => ^id, "changes" => ^fields, "success" => true}
           } = JSON.decode!(List.last(request.messages).content)

    reply(model, participant, "listener", nil)
  end
end
