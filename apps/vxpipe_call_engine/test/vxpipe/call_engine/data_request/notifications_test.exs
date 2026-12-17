defmodule Vxpipe.CallEngine.DataRequest.NotificationsTest do
  use ExUnit.Case, async: true
  import Vxpipe.CallEngine.DataRequestFixture
  alias Vxpipe.AgentRuntime.Input
  alias Vxpipe.CallEngine.CallVariables

  def record(parent, pin, digest, receipt) do
    send(parent, {:recorded, pin, digest, receipt})
    {:ok, receipt}
  end

  setup do
    {writer, context, pin} = data_room(data_request_source: {__MODULE__, self()})
    {:dispatch, attempt} = CallVariables.request_data(writer, context)
    principal = Map.put(callback(attempt, pin), :recipient_activation_id, "act_return")

    values = %{
      "customer" => %{"found" => false, "id" => "customer-2"},
      "intake" => %{"note" => "not located"}
    }

    %{writer: writer, attempt: attempt, pin: pin, principal: principal, values: values}
  end

  test "writer loss withdraws a prepared but unaccepted response exactly once", ctx do
    %{writer: writer, attempt: %{id: id}, principal: auth, values: values, pin: pin} = ctx
    assert {:ok, receipt} = CallVariables.patch(writer, auth, id, values)
    assert_receive {:vxpipe_data_request, notice}
    assert {:ok, _, _token} = CallVariables.data_event(writer, notice, :prepare)
    assert {:ok, ^receipt} = CallVariables.patch(writer, auth, id, values)
    refute_received {:recorded, _, _, _}

    monitor = Process.monitor(writer)
    Process.exit(writer, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^writer, :killed}
    {:ok, digest} = Vxpipe.CallEngine.external_variable_digest(values)
    assert_receive {:recorded, ^pin, ^digest, %{superseded_at: %DateTime{} = time} = final}, 1_000
    assert final == %{receipt | superseded_at: time}
    refute_receive {:recorded, _, _, _}
  end

  test "immediate writer loss after queue acceptance never rewrites the acknowledgement", ctx do
    %{writer: writer, attempt: %{id: id}, principal: auth, values: values, pin: pin} = ctx
    assert {:ok, receipt} = CallVariables.patch(writer, auth, id, values)
    assert_receive {:vxpipe_data_request, notice}
    assert {:ok, _, token} = CallVariables.data_event(writer, notice, :prepare)
    assert :ok = CallVariables.data_event(writer, notice, {:accept, token})

    monitor = Process.monitor(writer)
    Process.exit(writer, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^writer, :killed}
    assert_receive {:recorded, ^pin, _, %{queued_at: %DateTime{} = time} = final}, 1_000
    assert final == %{receipt | queued_at: time}
    refute_receive {:recorded, _, _, _}
  end

  test "one opaque room event yields one filtered engine input and records acknowledgement independently",
       ctx do
    %{writer: writer, attempt: attempt, principal: auth, values: values, pin: pin} = ctx
    id = attempt.id
    hidden = Map.put(values, "private", %{"secret" => "withheld"})
    assert {:error, :forbidden} = CallVariables.patch(writer, auth, id, hidden)
    refute_received {:vxpipe_data_request, _}
    assert {:ok, %{event_id: evt} = receipt} = CallVariables.patch(writer, auth, id, values)

    assert_receive {:vxpipe_data_request,
                    %{
                      event_id: ^evt,
                      writer: ^writer,
                      request_id: ^id,
                      participant_key: "reception",
                      activation_id: "act_return"
                    } = notice}

    refute :erlang.term_to_binary(notice) =~ "not located"
    refute :erlang.term_to_binary(notice) =~ "withheld"
    assert {:ok, ^receipt} = CallVariables.patch(writer, auth, id, values)
    refute_received {:vxpipe_data_request, _}

    task = Task.async(fn -> CallVariables.data_event(writer, notice, :prepare) end)
    assert {:error, :stale} = Task.await(task)

    assert {:error, :stale} =
             CallVariables.data_event(writer, %{notice | activation_id: "old"}, :prepare)

    assert {:ok, %Input{origin: :engine} = input, token} =
             CallVariables.data_event(writer, notice, :prepare)

    assert %{"type" => "platform_event", "event" => "call_variables_updated", "data" => data} =
             JSON.decode!(Input.encode(input))

    assert data == %{
             "event_id" => evt,
             "request_id" => id,
             "global_revision" => 1,
             "success" => false,
             "changes" => values
           }

    # Dropping the first reply cannot lose the input or stamp queue acceptance.
    assert {:ok, ^receipt} = CallVariables.patch(writer, auth, id, values)
    assert {:ok, ^input, ^token} = CallVariables.data_event(writer, notice, :prepare)
    assert {:error, :stale} = CallVariables.data_event(writer, notice, {:accept, make_ref()})
    assert :ok = CallVariables.data_event(writer, notice, {:accept, token})
    assert :ok = CallVariables.data_event(writer, notice, {:accept, token})
    assert {:error, :stale} = CallVariables.data_event(writer, notice, :prepare)
    assert {:error, :stale} = CallVariables.data_event(writer, notice, :withdraw)

    assert {:ok, %{queued_at: %DateTime{}, superseded_at: nil} = queued} =
             CallVariables.patch(writer, auth, id, values)

    {:ok, digest} = Vxpipe.CallEngine.external_variable_digest(values)
    assert_receive {:recorded, ^pin, ^digest, ^queued}, 1000
    refute_received {:vxpipe_data_request, _}
  end

  test "withdrawal preserves the commit, prevents acceptance, and synchronizes its timestamp",
       ctx do
    %{writer: writer, attempt: %{id: id}, principal: auth, values: values, pin: pin} = ctx
    assert {:ok, committed} = CallVariables.patch(writer, auth, id, values)
    assert_receive {:vxpipe_data_request, notice}
    assert {:ok, _, token} = CallVariables.data_event(writer, notice, :prepare)
    assert :ok = CallVariables.data_event(writer, notice, :withdraw)
    assert {:error, :stale} = CallVariables.data_event(writer, notice, {:accept, token})
    assert {:error, :stale} = CallVariables.data_event(writer, notice, :prepare)
    assert_receive {:recorded, ^pin, _, %{superseded_at: %DateTime{} = time} = withdrawn}, 1000
    assert withdrawn == %{committed | superseded_at: time}
    assert {:ok, ^withdrawn} = CallVariables.patch(writer, auth, id, values)
    refute_received {:vxpipe_data_request, _}
  end

  test "an earlier failure cannot start a turn using the next attempt's retry budget", ctx do
    %{writer: writer, attempt: attempt, principal: principal} = ctx

    :sys.replace_state(writer, fn state ->
      state = Vxpipe.CallEngine.DataRequest.Decisions.invalidate(state, fn _ -> true end)

      put_in(
        state.requests.owners[attempt.participant_id].lifecycle.deadline,
        System.monotonic_time(:millisecond)
      )
    end)

    assert_receive {:vxpipe_data_request, %{status: :invalidated} = notice}
    assert {:ok, _, ticket} = CallVariables.data_event(writer, notice, :prepare)
    {connection, attachment} = attempt.connection

    context =
      Map.merge(principal, %{
        room_id: attempt.room_id,
        source_participant_id: attempt.caller_id,
        agent_participant_id: attempt.participant_id,
        activation_id: attempt.activation_id,
        connection_id: connection,
        attachment: attachment,
        tool_call_id: "again"
      })

    assert {:dispatch, _} = CallVariables.request_data(writer, context)
    assert {:error, :stale} = CallVariables.data_event(writer, notice, {:accept, ticket})
    assert {:error, :stale} = CallVariables.data_event(writer, notice, :prepare)
  end

  test "a previously acknowledged event cannot start a delayed turn after revocation", ctx do
    %{writer: writer, attempt: %{id: id}, principal: auth, values: values, pin: pin} = ctx
    assert {:ok, _} = CallVariables.patch(writer, auth, id, values)
    assert_receive {:vxpipe_data_request, notice}
    assert {:ok, _, ticket} = CallVariables.data_event(writer, notice, :prepare)
    assert :ok = CallVariables.data_event(writer, notice, {:accept, ticket})
    assert :ok = GenServer.call(writer, {:disable_destination, pin.id})
    assert {:error, :stale} = CallVariables.data_event(writer, notice, {:accept, ticket})
    assert_receive {:recorded, _, _, %{queued_at: %DateTime{}, superseded_at: nil}}
    refute_received {:recorded, _, _, _}
  end

  test "invalidation follows the activation that received the response", ctx do
    %{writer: writer, attempt: %{id: id}, principal: auth, values: values, pin: pin} = ctx
    assert {:ok, _} = CallVariables.patch(writer, auth, id, values)
    assert_receive {:vxpipe_data_request, %{activation_id: "act_return"}}
    assert :ok = GenServer.call(writer, {:disable_destination, pin.id})

    assert_receive {:vxpipe_data_request,
                    %{activation_id: "act_return", status: :invalidated} = notice}

    assert {:ok, input, _} = CallVariables.data_event(writer, notice, :prepare)

    assert %{"event" => "data_request_status", "data" => %{"outcome" => "invalidated"}} =
             JSON.decode!(Input.encode(input))
  end

  test "ordinary API writes and failed callbacks emit no room event", ctx do
    %{writer: writer, attempt: %{id: id}, principal: auth, values: values, pin: pin} = ctx
    api = Map.merge(auth, %{source: :api, principal_id: "key", outputs: pin.fields})

    assert {:ok, _} =
             CallVariables.patch(writer, api, "patch", %{"intake" => %{"note" => "edited"}})

    assert {:ok, %{failed_at: _}} =
             CallVariables.patch(writer, %{auth | recipients: %{}}, id, values)

    refute_received {:vxpipe_data_request, _}
  end
end
