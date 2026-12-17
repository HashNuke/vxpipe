defmodule Vxpipe.CallEngine.DataRequest.PatchTest do
  use ExUnit.Case, async: true
  import Vxpipe.CallEngine.CallVariablesFixture
  import Vxpipe.CallEngine.DataRequestFixture
  alias Vxpipe.CallEngine.CallVariables
  alias Vxpipe.CallEngine.CallVariables.{BaselineSnapshot, UpdateSnapshot}

  test "a callback can update every declared field in the exported sections and no others" do
    {server, context, destination} = data_room()
    {:dispatch, attempt} = CallVariables.request_data(server, context)
    auth = callback(attempt, destination)
    assert Enum.sort(Map.keys(attempt.variables)) == ["customer", "intake"]
    original = CallVariables.briefing_values(server)
    success = %{"customer" => %{"found" => true}}

    # This URL's old field list allowed private.secret and omitted intake.summary.
    # The authority belongs to the requesting participant instead.
    for {section, patch} <- [{"private", %{"secret" => "no"}}, {"intake", %{"other" => "no"}}] do
      assert {:error, :forbidden} =
               CallVariables.patch(server, auth, attempt.id, Map.put(success, section, patch))

      assert CallVariables.briefing_values(server) == original
    end

    payload = %{
      "customer" => %{"found" => true, "profile" => %{"city" => "York"}},
      "intake" => %{"summary" => "matched"}
    }

    assert {:ok, %{success: true}} = CallVariables.patch(server, auth, attempt.id, payload)

    assert %{
             "customer" => %{"profile" => %{"city" => "York"}},
             "intake" => %{"summary" => "matched"}
           } = CallVariables.briefing_values(server)
  end

  test "a response validates every section then commits one private snapshot and replays its receipt" do
    {server, context, destination} = data_room(archive_handoff: open_archive())
    assert_receive {:test_archive_write, writer, %BaselineSnapshot{}}
    send(writer, {:test_archive_write_result, :ok})
    assert {:dispatch, attempt} = CallVariables.request_data(server, context)

    auth = callback(attempt, destination)

    id = attempt.id

    values = %{
      "customer" => %{"found" => false, "id" => "customer-1"},
      "intake" => %{"priority" => 3, "note" => "missing"}
    }

    original = CallVariables.briefing_values(server)

    for {name, patch} <- [{"unknown", %{"x" => 1}}, {"intake", %{}}, {"intake", nil}] do
      assert {:error, :invalid_patch} =
               CallVariables.patch(server, auth, id, Map.put(values, name, patch))
    end

    for invalid <- [
          Map.delete(values, "customer"),
          put_in(values, ["intake", "note"], "bad" <> <<0>>),
          put_in(values, ["customer", "found"], nil),
          put_in(values, ["customer", "found"], "true"),
          put_in(values, ["intake", "priority"], "bad"),
          put_in(values, ["intake", "undeclared"], "secret")
        ] do
      assert {:error, _} = CallVariables.patch(server, auth, id, invalid)
      assert CallVariables.briefing_values(server) == original
    end

    for wrong <- [
          %{auth | tenant_id: "other"},
          %{auth | call_id: "other"},
          %{auth | incarnation_id: "other"},
          put_in(auth.destination.id, "other")
        ] do
      assert {:error, _} = CallVariables.patch(server, wrong, id, values)
    end

    results =
      1..5
      |> Task.async_stream(fn _ -> CallVariables.patch(server, auth, id, values) end,
        timeout: 5000
      )
      |> Enum.map(fn {:ok, result} -> result end)
      |> Enum.uniq()

    assert [
             {:ok,
              %{
                success: false,
                global_revision: 1,
                section_revisions: %{"customer" => 1, "intake" => 1},
                committed_at: %DateTime{} = created,
                queued_at: nil,
                superseded_at: nil,
                event_id: event
              }}
           ] = results

    assert {:error, :conflict} =
             CallVariables.patch(server, auth, id, put_in(values, ["intake", "note"], "changed"))

    assert_receive {:test_archive_write, writer,
                    %UpdateSnapshot{
                      source: :data_request,
                      participant_id: nil,
                      request_id: ^id,
                      event_id: ^event
                    } = snapshot}

    send(writer, {:test_archive_write_result, :ok})

    assert snapshot.occurred_at == created

    assert snapshot.changed_paths_by_section == %{
             "customer" => [["found"]],
             "intake" => [["note"], ["priority"]]
           }

    assert snapshot.sections["customer"].value["profile"]["city"] == "Exampleville"
    assert snapshot.sections["customer"].value["found"] == false

    assert {:ok, :pending} =
             CallVariables.request_data(server, %{context | tool_call_id: "another"})
  end

  test "only a callback requests delivery, even with no notification flag" do
    {server, context, destination} = data_room(evidence: ["intake"])
    {:dispatch, request} = CallVariables.request_data(server, context)
    principal = Map.take(request, [:tenant_id, :call_id, :incarnation_id])
    auth = callback(request, destination)

    api =
      Map.merge(principal, %{
        source: :api,
        principal_id: "writer",
        outputs: destination.fields,
        live: true
      })

    values = %{"customer" => %{"found" => true}}

    assert {:ok, %{committed_at: %DateTime{}, queued_at: nil, superseded_at: nil} = receipt} =
             CallVariables.patch(server, auth, request.id, values)

    assert {:ok, ^receipt} = CallVariables.patch(server, auth, request.id, values)
    assert [receipt.event_id] == Map.keys(:sys.get_state(server).requests.pending)

    assert {:ok, %{committed_at: %DateTime{}} = edit} =
             CallVariables.patch(server, api, "edit", %{"intake" => %{"note" => "different"}})

    assert %{"customer" => %{"found" => nil}} = CallVariables.briefing_values(server)
    assert :sys.get_state(server).requests.pending == %{}
    refute Map.has_key?(edit, :queued_at)
    refute Map.has_key?(edit, :notification)

    assert {:ok, %{superseded_at: %DateTime{} = ended} = superseded} =
             CallVariables.patch(server, auth, request.id, values)

    assert superseded == %{receipt | superseded_at: ended}
    assert {:ok, ^superseded} = CallVariables.patch(server, auth, request.id, values)
    assert :sys.get_state(server).requests.pending == %{}
  end

  test "the first receipt already reflects a withdrawal cascaded from another owner's evidence" do
    {server, context, destination} = data_room(evidence: ["customer"], second: true)
    other = %{context | agent_participant_id: "part_second", activation_id: "act_second"}
    {:dispatch, earlier} = CallVariables.request_data(server, other)
    auth = callback(earlier, destination)

    assert {:ok, _} =
             CallVariables.patch(server, auth, earlier.id, %{"customer" => %{"verified" => true}})

    {:dispatch, attempt} = CallVariables.request_data(server, context)
    auth = callback(attempt, destination)
    values = %{"customer" => %{"found" => true}}

    assert {:ok, %{superseded_at: %DateTime{}, queued_at: nil} = first} =
             CallVariables.patch(server, auth, attempt.id, values)

    assert {:ok, ^first} = CallVariables.patch(server, auth, attempt.id, values)

    assert %{"customer" => %{"found" => nil, "verified" => nil}} =
             CallVariables.briefing_values(server)
  end

  test "only the room can establish the recipient and a new activation can respond for its own binding" do
    alias Vxpipe.CallEngine.Command.PatchVariables
    alias Vxpipe.CallEngine.RoomAuthority.{State, VariableUpdates}
    {server, context, destination} = data_room(protected: true, second: true)
    {:dispatch, attempt} = CallVariables.request_data(server, context)
    other = %{context | agent_participant_id: "part_second", activation_id: "act_second"}
    {:dispatch, second} = CallVariables.request_data(server, other)

    agent = %{flow_key: "reception", kind: :agent, participant_id: attempt.participant_id}

    old = %{flow_key: "second", kind: :agent, participant_id: second.participant_id}
    plan = %{participants: %{"reception" => agent, "second" => old}}

    room =
      struct(State,
        snapshot: %{incarnation_id: context.incarnation_id},
        startup_ready?: true,
        participant_transfer_runtime: %{plan: plan},
        participant_ids: MapSet.new([attempt.participant_id, second.participant_id]),
        committed_departures: MapSet.new([second.participant_id]),
        participant_roles: %{second.participant_id => :agent, attempt.participant_id => :agent},
        pending_participant_transfer: %{
          handoff: %{stage: :releasing},
          request: %{destination_participant_id: attempt.participant_id},
          preparation: %{
            destination: %{participant: Map.put(agent, :activation_id, "handoff")}
          }
        },
        text_capability: %{
          participant_id: second.participant_id,
          activation_id: second.activation_id,
          pid: self()
        }
      )

    for role <- [:human, :monitor] do
      reassigned = put_in(room.participant_roles[attempt.participant_id], role)
      assert VariableUpdates.requester(reassigned) == nil
    end

    # A generic join with the same ID cannot stand in for an agent activation.
    assert VariableUpdates.requester(%{room | pending_participant_transfer: nil}) == nil
    assert VariableUpdates.requester(room) == {"reception", attempt.participant_id, "handoff"}

    current = %{
      room
      | pending_participant_transfer: nil,
        text_capability: %{
          participant_id: attempt.participant_id,
          activation_id: "new",
          pid: self()
        }
    }

    assert VariableUpdates.requester(current) == {"reception", attempt.participant_id, "new"}
    refute VariableUpdates.requester(put_in(current.text_capability.activation_id, nil))

    spoofed = callback(second, destination)
    absent = PatchVariables.new(spoofed, second.id, %{"customer" => %{"verified" => true}})

    assert {:reply, {:ok, %{failure_reason: :participant_unavailable}}, ^room} =
             VariableUpdates.apply_patch(absent, room)

    present = PatchVariables.new(spoofed, attempt.id, %{"customer" => %{"found" => true}})

    assert {:reply, {:ok, %{success: true, global_revision: 1}}, ^room} =
             VariableUpdates.apply_patch(present, room)
  end

  test "a missing requester consumes only the request and its failed receipt survives their return" do
    {server, context, destination} = data_room(archive_handoff: open_archive())
    assert_receive {:test_archive_write, writer, %BaselineSnapshot{}}
    send(writer, {:test_archive_write_result, :ok})
    {:dispatch, attempt} = CallVariables.request_data(server, context)
    principal = callback(attempt, destination)
    absent = %{principal | recipients: %{"billing" => attempt.participant_id}}
    original = CallVariables.briefing_values(server)
    values = %{"customer" => %{"found" => true}, "intake" => %{"note" => "confidential"}}
    id = attempt.id

    assert {:error, :invalid_patch} =
             CallVariables.patch(server, absent, id, %{"customer" => %{"found" => "true"}})

    assert {:ok,
            %{request_id: ^id, failed_at: %DateTime{}, failure_reason: :participant_unavailable} =
              failure} =
             CallVariables.patch(server, absent, id, values)

    refute Map.has_key?(failure, :committed_at)
    refute Map.has_key?(failure, :success)

    assert {:error, :conflict} =
             CallVariables.patch(
               server,
               principal,
               id,
               Map.put(values, "invalid", %{"secret" => true})
             )

    assert {:error, :conflict} =
             CallVariables.patch(
               server,
               principal,
               id,
               put_in(values, ["customer", "unknown"], "x")
             )

    assert {:ok, ^failure} = CallVariables.patch(server, principal, id, values)

    assert {:error, :conflict} =
             CallVariables.patch(
               server,
               principal,
               id,
               put_in(values, ["customer", "found"], false)
             )

    assert CallVariables.briefing_values(server) == original
    state = :sys.get_state(server)
    assert state.global_revision == 0
    assert state.requests.pending == %{}
    assert state.requests.owners[context.agent_participant_id].lifecycle.success == nil
    refute_received {:test_archive_write, _, %UpdateSnapshot{}}
  end

  test "reverse callbacks for a shared endpoint cannot write for an absent agent even on a section conflict" do
    {server, context, destination} = data_room(second: true)
    {:dispatch, first} = CallVariables.request_data(server, context)
    other = %{context | agent_participant_id: "part_second", activation_id: "act_second"}
    {:dispatch, second} = CallVariables.request_data(server, other)
    auth = callback(second, destination)

    assert {:ok, %{global_revision: 1}} =
             CallVariables.patch(server, auth, second.id, %{"customer" => %{"verified" => true}})

    original = CallVariables.briefing_values(server)

    assert {:ok, %{failure_reason: :participant_unavailable}} =
             CallVariables.patch(server, auth, first.id, %{"customer" => %{"found" => true}})

    assert CallVariables.briefing_values(server) == original
    assert :sys.get_state(server).global_revision == 1
    assert map_size(:sys.get_state(server).requests.pending) == 1
  end

  test "an admitted request routes by its authenticated destination and ID only for that writer's lifetime" do
    {server, context, destination} = data_room()
    {:dispatch, request} = CallVariables.request_data(server, context)
    id = request.id
    assert request.participant_key == "reception"
    assert DateTime.diff(request.expires_at, request.requested_at) == 120

    route =
      Map.take(request, [
        :tenant_id,
        :call_id,
        :room_id,
        :incarnation_id,
        :participant_key,
        :participant_id,
        :activation_id
      ])

    assert {:ok, ^route} = Vxpipe.CallEngine.data_request_target(destination, id)

    for pin <- [
          %{destination | tenant: "other"},
          %{destination | id: "other"},
          %{destination | revision: 3}
        ] do
      assert {:error, :not_found} = Vxpipe.CallEngine.data_request_target(pin, id)
    end

    ref = Process.monitor(server)
    GenServer.stop(server)
    assert_receive {:DOWN, ^ref, :process, ^server, _}
    assert {:error, :not_found} = Vxpipe.CallEngine.data_request_target(destination, id)
  end

  test "ordinary API writes cannot impersonate a decision or overwrite an in-flight section" do
    {server, context, destination} = data_room()
    {:dispatch, request} = CallVariables.request_data(server, context)

    principal = %{
      source: :api,
      tenant_id: request.tenant_id,
      call_id: request.call_id,
      incarnation_id: request.incarnation_id,
      principal_id: "writer",
      outputs: destination.fields
    }

    assert {:error, :forbidden} =
             CallVariables.patch(server, principal, "key", %{"customer" => %{"found" => true}})

    assert {:ok, %{global_revision: 1}} =
             CallVariables.patch(server, principal, "key", %{"intake" => %{"note" => "new"}})

    assert {:error, :forbidden} =
             CallVariables.patch(server, %{principal | outputs: %{}}, "key", %{
               "intake" => %{"note" => "new"}
             })

    auth = callback(request, destination)

    assert {:error, :conflict} =
             CallVariables.patch(server, auth, request.id, %{
               "customer" => %{"found" => true},
               "intake" => %{"note" => "old"}
             })

    assert {:ok, %{success: true, global_revision: 2}} =
             CallVariables.patch(server, auth, request.id, %{"customer" => %{"found" => true}})

    assert {:ok, :succeeded} =
             CallVariables.request_data(server, %{context | tool_call_id: "another"})
  end

  test "concurrent invocations register only one request and the duplicate cannot dispatch" do
    {server, context, _destination} = data_room()

    for invalid <- [Map.delete(context, :activation_id), %{context | activation_id: ""}, %{}] do
      assert {:error, :forbidden} = CallVariables.request_data(server, invalid)
    end

    results =
      1..8
      |> Task.async_stream(
        fn i ->
          CallVariables.request_data(server, %{context | tool_call_id: "tool-#{i}"})
        end,
        timeout: 5000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert [{:dispatch, request}] = Enum.filter(results, &match?({:dispatch, _}, &1))
    assert Enum.count(results, &(&1 == {:ok, :pending})) == 7
    assert request.caller_id == context.source_participant_id
    assert request.activation_id == context.activation_id
    assert request.incarnation_id == context.incarnation_id
    assert request.variables["customer"].value["id"] == "customer-1"
    refute Map.has_key?(request.variables, "private")
    refute inspect(request) =~ "customer-1"

    assert {:error, :forbidden} =
             CallVariables.request_data(server, %{context | incarnation_id: "different"})
  end

  test "invalidating an undecided request leaves its nil section at the original revision" do
    {server, context, destination} = data_room(evidence: ["intake"])
    {:dispatch, request} = CallVariables.request_data(server, context)
    principal = Map.take(request, [:tenant_id, :call_id, :incarnation_id])

    api =
      Map.merge(principal, %{source: :api, principal_id: "writer", outputs: destination.fields})

    assert {:ok, _} =
             CallVariables.patch(server, Map.put(api, :live, true), "edit", %{
               "intake" => %{"note" => "different"}
             })

    state = :sys.get_state(server)
    assert state.sections["customer"].revision == 0
    assert state.requests.pending == %{}
  end

  test "evidence changes withdraw success without restarting the window" do
    {server, context, destination} = data_room(evidence: ["intake"])
    {:dispatch, request} = CallVariables.request_data(server, context)
    principal = Map.take(request, [:tenant_id, :call_id, :incarnation_id])
    auth = callback(request, destination)

    api =
      Map.merge(principal, %{source: :api, principal_id: "writer", outputs: destination.fields})

    assert {:ok, %{success: true}} =
             CallVariables.patch(server, auth, request.id, %{"customer" => %{"found" => true}})

    assert {:ok, _} =
             CallVariables.patch(server, api, "edit", %{"intake" => %{"note" => "different"}})

    assert %{"customer" => %{"found" => nil}} = CallVariables.briefing_values(server)

    assert {:ok, :pending} =
             CallVariables.request_data(server, %{context | tool_call_id: "later"})

    assert {:ok, %{global_revision: 1}} =
             CallVariables.patch(server, auth, request.id, %{"customer" => %{"found" => true}})

    assert %{"customer" => %{"found" => nil}} = CallVariables.briefing_values(server)
  end

  test "retry clears a rejection before capturing values and revisions" do
    {server, context, destination} = data_room()
    {:dispatch, request} = CallVariables.request_data(server, context)

    auth = callback(request, destination)

    assert {:ok, _} =
             CallVariables.patch(server, auth, request.id, %{"customer" => %{"found" => false}})

    :sys.replace_state(server, fn state ->
      put_in(
        state.requests.owners[context.agent_participant_id].lifecycle.deadline,
        System.monotonic_time(:millisecond)
      )
    end)

    assert {:dispatch, retry} =
             CallVariables.request_data(server, %{context | tool_call_id: "again"})

    assert retry.id != request.id
    assert %{revision: 2, value: %{"found" => nil}} = retry.variables["customer"]

    assert {:ok, %{success: true}} =
             CallVariables.patch(server, auth, retry.id, %{"customer" => %{"found" => true}})

    assert %{"found" => nil} = request.variables["customer"].value
  end

  test "verification on one route does not block another source going to the same destination" do
    {server, context, destination} = data_room(protected: true)
    transfer = transfer_check(server, context)

    assert transfer.("direct", "billing")
    assert transfer.("reception", "support")
    refute transfer.("reception", "billing")

    {:dispatch, attempt} = CallVariables.request_data(server, context)
    assert transfer.("direct", "billing")
    refute transfer.("reception", "billing")

    assert {:ok, _} =
             CallVariables.patch(server, callback(attempt, destination), attempt.id, %{
               "customer" => %{"found" => true}
             })

    assert transfer.("reception", "billing")
    assert transfer.("direct", "billing")
  end

  test "two sources protecting the same destination each require their own success" do
    {server, context, destination} = data_room(protected: true, second: true)
    transfer = transfer_check(server, context)
    {:dispatch, attempt} = CallVariables.request_data(server, context)

    assert {:ok, _} =
             CallVariables.patch(server, callback(attempt, destination), attempt.id, %{
               "customer" => %{"found" => true}
             })

    assert transfer.("reception", "billing")
    refute transfer.("second", "billing")
  end

  defp transfer_check(server, context) do
    bindings =
      Map.new(:sys.get_state(server).requests.owners, fn {_, owner} ->
        {owner.participant_key, owner.binding}
      end)

    fn source, target ->
      Vxpipe.CallEngine.DataRequest.Access.transfer?(%{data_requests: bindings}, %{
        source_flow_key: source,
        destination_flow_key: target,
        caller_participant_id: context.source_participant_id,
        incarnation_id: context.incarnation_id,
        connection_id: context.connection_id,
        attachment: context.attachment
      })
    end
  end

  test "protected destinations and tool arguments require the current caller's trusted result" do
    alias Vxpipe.CallEngine.DataRequest.Access
    {server, context, destination} = data_room(protected: true, evidence: ["intake"])
    {:dispatch, request} = CallVariables.request_data(server, context)

    auth = callback(request, destination)

    access = fn caller, action ->
      Access.allowed?(
        context.incarnation_id,
        caller,
        {context.connection_id, context.attachment},
        action
      )
    end

    alias Vxpipe.CallEngine.Tool.{Context, CurrentTime, InvocationBinding, InvocationExecution}

    binding = %InvocationBinding{
      name: "lookup",
      handler: {:host, CurrentTime},
      conversation_mode: :blocking
    }

    [descriptor] = Access.bind([%{name: "lookup", binding: binding}], ["lookup"])

    ctx =
      struct!(
        Context,
        context
        |> Map.merge(%{connection_id: "c", command_id: "cmd", correlation_id: "event"})
      )

    run = fn -> InvocationExecution.run(descriptor.binding, %{}, ctx, 1024) end
    assert {:error, :tool_failed} = run.()
    caller = context.source_participant_id
    refute access.(caller, {:transfer, "reception", "billing"})
    refute access.(caller, {:tool, "lookup", %{}})

    assert {:ok, _} =
             CallVariables.patch(server, auth, request.id, %{
               "customer" => %{"found" => true, "id" => "verified"},
               "intake" => %{"priority" => 3}
             })

    assert {:ok, %{"timezone" => "UTC"}} = run.()
    assert access.(caller, {:transfer, "reception", "billing"})
    refute access.("new-caller", {:transfer, "reception", "billing"})
    assert access.(caller, {:tool, "lookup", %{"id" => "verified"}})
    refute access.(caller, {:tool, "lookup", %{"id" => "other"}})
    refute access.(caller, {:tool, "lookup", %{"account" => "other"}})
    assert access.(caller, {:tool, "lookup", %{"priority" => 3}})
    refute access.(caller, {:tool, "lookup", %{"priority" => 3.0}})
    refute access.(caller, {:tool, "lookup", %{"found" => true}})

    api =
      Map.merge(Map.take(request, [:tenant_id, :call_id, :incarnation_id]), %{
        source: :api,
        principal_id: "writer",
        outputs: destination.fields
      })

    assert {:ok, _} =
             CallVariables.patch(server, api, "edit", %{"intake" => %{"note" => "different"}})

    refute access.(caller, {:transfer, "reception", "billing"})
    refute access.(caller, {:tool, "lookup", %{"id" => "verified"}})
    assert {:error, :tool_failed} = run.()
  end

  test "a replacement caller cannot replay the previous caller's decision or receive its update" do
    {server, context, destination} = data_room()
    {:dispatch, attempt} = CallVariables.request_data(server, context)
    principal = callback(attempt, destination)
    values = %{"customer" => %{"found" => true}}
    assert {:ok, receipt} = CallVariables.patch(server, principal, attempt.id, values)
    assert :ok = CallVariables.caller_connection(server, "another", :attach, "other", make_ref())
    assert %{"customer" => %{"found" => true}} = CallVariables.briefing_values(server)

    replacement = make_ref()

    assert :ok =
             CallVariables.caller_connection(
               server,
               context.source_participant_id,
               :attach,
               "new",
               replacement
             )

    assert %{"customer" => %{"found" => nil}} = CallVariables.briefing_values(server)
    refute Map.has_key?(:sys.get_state(server).requests.pending, receipt.event_id)
    assert {:error, :expired} = CallVariables.patch(server, principal, attempt.id, values)

    assert {:error, :forbidden} =
             CallVariables.request_data(server, %{context | tool_call_id: "stale"})

    assert {:ok, :pending} =
             CallVariables.request_data(server, %{
               context
               | connection_id: "new",
                 attachment: replacement,
                 tool_call_id: "new"
             })
  end

  test "explicit destination disable revokes private authority in this tenant immediately" do
    {server, context, destination} = data_room()
    {:dispatch, attempt} = CallVariables.request_data(server, context)
    principal = callback(attempt, destination)
    values = %{"customer" => %{"found" => true}}
    assert {:ok, receipt} = CallVariables.patch(server, principal, attempt.id, values)
    assert :ok = Vxpipe.CallEngine.revoke_data_destination("different-tenant", destination.id)
    assert {:ok, ^receipt} = CallVariables.patch(server, principal, attempt.id, values)
    assert :ok = Vxpipe.CallEngine.revoke_data_destination(context.tenant_id, destination.id)
    pending = :sys.get_state(server).requests.pending
    assert [{_, {nil, %{status: :invalidated}}}] = Map.to_list(pending)
    assert :ok = Vxpipe.CallEngine.revoke_data_destination(context.tenant_id, destination.id)
    assert :sys.get_state(server).requests.pending == pending
    assert %{"customer" => %{"found" => nil}} = CallVariables.briefing_values(server)
    refute Map.has_key?(:sys.get_state(server).requests.pending, receipt.event_id)
    assert {:error, :forbidden} = CallVariables.patch(server, principal, attempt.id, values)

    assert {:error, :forbidden} =
             CallVariables.request_data(server, %{context | tool_call_id: "later"})
  end

  test "a recycled connection ID cannot carry admission or replay across attachments" do
    {server, context, destination} = data_room()
    {:dispatch, attempt} = CallVariables.request_data(server, context)
    principal = callback(attempt, destination)

    assert {:ok, _} =
             CallVariables.patch(server, principal, attempt.id, %{
               "customer" => %{"found" => true}
             })

    fresh = %{context | tool_call_id: "second"}
    assert {:ok, :succeeded} = CallVariables.request_data(server, fresh)
    replacement = make_ref()

    assert :ok =
             CallVariables.caller_connection(
               server,
               context.source_participant_id,
               :attach,
               context.connection_id,
               replacement
             )

    assert {:error, :forbidden} = CallVariables.request_data(server, fresh)

    assert {:ok, :pending} =
             CallVariables.request_data(server, %{fresh | attachment: replacement})
  end

  test "older simultaneous connections cannot use the current caller's grant" do
    alias Vxpipe.CallEngine.DataRequest.Access
    alias Vxpipe.CallEngine.Tool.{Context, CurrentTime, InvocationBinding, InvocationExecution}
    {server, context, destination} = data_room(protected: true)
    {:dispatch, attempt} = CallVariables.request_data(server, context)
    principal = callback(attempt, destination)

    assert {:ok, _} =
             CallVariables.patch(server, principal, attempt.id, %{
               "customer" => %{"found" => true}
             })

    binding = %InvocationBinding{
      name: "lookup",
      handler: {:host, CurrentTime},
      protected?: true,
      conversation_mode: :blocking
    }

    stale =
      struct(
        Context,
        Map.merge(context, %{
          command_id: "cmd",
          correlation_id: "event",
          connection_id: "old",
          attachment: make_ref()
        })
      )

    assert {:error, :tool_failed} = InvocationExecution.run(binding, %{}, stale, 1024)

    request =
      Map.merge(context, %{
        source_flow_key: "reception",
        destination_flow_key: "billing",
        caller_participant_id: context.source_participant_id
      })

    plan = %{
      data_requests: %{
        "reception" =>
          :sys.get_state(server).requests.owners[context.agent_participant_id].binding
      }
    }

    caller = context.source_participant_id
    connection = %{participant_id: caller, admission: :main, attachment: context.attachment}
    unique = %{context.connection_id => connection}
    both = Map.put(unique, "old", %{connection | attachment: make_ref()})
    assert Access.caller_attachment(unique, caller) == context.attachment
    refute Access.transfer?(plan, %{request | attachment: Access.caller_attachment(both, caller)})
    assert Access.transfer?(plan, request)
    refute Access.transfer?(plan, %{request | attachment: make_ref()})
    refute Access.transfer?(plan, %{request | connection_id: "old"})
  end

  def check(recipient, pin) do
    send(recipient, {:check_pin, self(), pin})

    receive do
      {:checked, result} -> result
    after
      1_000 -> {:error, :unavailable}
    end
  end

  test "protected use checks the current destination and revalidates the room after I/O" do
    {server, context, destination} =
      data_room(protected: true, data_request_source: {__MODULE__, self()})

    {:dispatch, attempt} = CallVariables.request_data(server, context)
    principal = callback(attempt, destination)

    assert {:ok, _} =
             CallVariables.patch(server, principal, attempt.id, %{
               "customer" => %{"found" => true}
             })

    allowed = fn ->
      Vxpipe.CallEngine.DataRequest.Access.allowed?(
        context.incarnation_id,
        context.source_participant_id,
        {context.connection_id, context.attachment},
        {:transfer, "reception", "billing"}
      )
    end

    outage = Task.async(allowed)
    assert_receive {:check_pin, worker, ^destination}, 500
    send(worker, {:checked, {:error, :unavailable}})
    refute Task.await(outage)
    assert %{"customer" => %{"found" => true}} = CallVariables.briefing_values(server)

    task = Task.async(allowed)
    assert_receive {:check_pin, worker, ^destination}, 500

    assert :ok =
             CallVariables.caller_connection(
               server,
               context.source_participant_id,
               :detach,
               context.connection_id,
               context.attachment
             )

    send(worker, {:checked, :ok})
    refute Task.await(task)
  end

  test "a disabled destination discovered on protected use clears the decision immediately" do
    {server, context, destination} =
      data_room(protected: true, data_request_source: {__MODULE__, self()})

    {:dispatch, attempt} = CallVariables.request_data(server, context)
    principal = callback(attempt, destination)

    assert {:ok, _} =
             CallVariables.patch(server, principal, attempt.id, %{
               "customer" => %{"found" => true}
             })

    task =
      Task.async(fn ->
        Vxpipe.CallEngine.DataRequest.Access.allowed?(
          context.incarnation_id,
          context.source_participant_id,
          {context.connection_id, context.attachment},
          {:tool, "lookup", %{}}
        )
      end)

    assert_receive {:check_pin, worker, ^destination}, 500
    send(worker, {:checked, {:error, :revoked}})
    refute Task.await(task)
    assert %{"customer" => %{"found" => nil}} = CallVariables.briefing_values(server)
    assert {:error, :forbidden} = CallVariables.request_data(server, context)
  end

  test "a missing destination adapter cannot authorize a protected action" do
    {server, context, destination} = data_room(protected: true, data_request_source: nil)
    {:dispatch, attempt} = CallVariables.request_data(server, context)
    principal = callback(attempt, destination)

    assert {:ok, _} =
             CallVariables.patch(server, principal, attempt.id, %{
               "customer" => %{"found" => true}
             })

    refute Vxpipe.CallEngine.DataRequest.Access.allowed?(
             context.incarnation_id,
             context.source_participant_id,
             {context.connection_id, context.attachment},
             {:transfer, "reception", "billing"}
           )
  end
end
