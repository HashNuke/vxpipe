defmodule Vxpipe.CallEngine.DataRequest.RoomWaitTest do
  use ExUnit.Case, async: false
  alias Vxpipe.CallEngine.TestDataRequestVoice
  alias Vxpipe.CallEngine.Event.AgentTurnCompleted
  alias Vxpipe.CallEngine.RoomAuthority.DataWait
  import Vxpipe.CallEngine.TestVoiceToolRoom

  setup tags do
    configure()

    TestDataRequestVoice.start(
      settings: %{
        timeout_seconds: tags[:timeout_seconds] || 120,
        evidence_sections: tags[:evidence] || []
      }
    )
  end

  test "incomplete context cannot crash or reserve in the room", ctx do
    assert {:error, _} = DataWait.request(Map.delete(ctx.context, :activation_id))
    assert {:error, _} = DataWait.request(Map.delete(ctx.context, :tenant_id))
    assert :sys.get_state(ctx.authority).data_wait == nil
  end

  test "idle coordination cannot strand an admitted request", ctx do
    lifecycle = GenServer.whereis(:sys.get_state(ctx.authority).call_lifecycle)
    :sys.suspend(lifecycle)

    try do
      deadline = System.monotonic_time(:millisecond) + 200
      assert {:dispatch, attempt} = DataWait.request(Map.put(ctx.context, :deadline_ms, deadline))
      assert is_binary(attempt.id)
    after
      :sys.resume(lifecycle)
    end
  end

  test "an unrepresentable pinned expiry is rejected before registration", ctx do
    :sys.replace_state(ctx.writer, fn state ->
      put_in(
        state.requests.owners[ctx.context.agent_participant_id].lifecycle.window,
        1_000_000_000_000_000
      )
    end)

    assert {:error, _} = DataWait.request(ctx.context)
    assert :sys.get_state(ctx.writer).requests.attempts == %{}
  end

  test "a slow writer does not block the room or replace a deadline with a retry timer", ctx do
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    wait = :sys.get_state(ctx.authority).data_wait
    :sys.suspend(ctx.writer)

    try do
      DataWait.failed(attempt)
      DataWait.failed(attempt)
      assert :sys.get_state(ctx.authority, 130).data_wait.timer == wait.timer
      assert {:message_queue_len, 1} = Process.info(ctx.writer, :message_queue_len)
      assert :erlang.read_timer(wait.timer) > 0
    after
      :sys.resume(ctx.writer)
    end

    assert_status(ctx, attempt, "delivery_failed", false)
  end

  test "a stale activation or expired tool never reserves an attempt", ctx do
    assert {:error, _} = DataWait.request(%{ctx.context | activation_id: "stale"})
    assert {:error, _} = DataWait.request(%{ctx.context | attachment: make_ref()})
    assert {:error, _} = DataWait.request(%{ctx.context | incarnation_id: "wrong"})

    assert {:error, _} =
             DataWait.request(
               Map.put(ctx.context, :deadline_ms, System.monotonic_time(:millisecond))
             )

    assert :sys.get_state(ctx.writer).requests.attempts == %{}
    assert :sys.get_state(ctx.authority).data_wait == nil
  end

  test "a queued admission past its deadline cannot leave a hidden request", ctx do
    :sys.suspend(ctx.writer)

    try do
      deadline = System.monotonic_time(:millisecond) + 60
      assert {:error, _} = DataWait.request(Map.put(ctx.context, :deadline_ms, deadline))
    after
      :sys.resume(ctx.writer)
    end

    assert :sys.get_state(ctx.writer).requests.attempts == %{}
  end

  test "an expired reservation cannot be handed to the delivery worker", ctx do
    # Collapse the gap between reservation and room acknowledgement.
    :sys.replace_state(ctx.writer, fn state ->
      put_in(state.requests.owners[ctx.context.agent_participant_id].lifecycle.window, 0)
    end)

    assert {:error, :unavailable} = DataWait.request(ctx.context)
    [attempt] = Map.values(:sys.get_state(ctx.writer).requests.attempts)
    assert_status(ctx, attempt, "timeout", true)
  end

  for prior_failure <- [true, false] do
    @prior_failure prior_failure
    @tag timeout_seconds: 1, evidence: ["crm"]
    test "a silent edit while a response is queued preserves the deadline after failure=#{prior_failure}",
         ctx do
      submit(ctx.room, ctx.caller, "Look that up", "lookup")
      assert_receive {:test_agent_runtime_stream, provider, _}
      assert {:dispatch, attempt} = DataWait.request(ctx.context)

      if @prior_failure do
        DataWait.failed(attempt)
        _ = :sys.get_state(ctx.authority)
      end

      assert {:ok, %{queued_at: nil}} =
               TestDataRequestVoice.respond(Map.put(ctx, :id, attempt.id))

      api =
        Map.merge(ctx.principal, %{
          source: :api,
          principal_id: "key",
          outputs: %{"crm" => ["reference"]}
        })

      assert {:ok, _} =
               Vxpipe.CallEngine.patch_variables(api, "edit", %{
                 "crm" => %{"reference" => "different"}
               })

      assert {:ok, %{superseded_at: %DateTime{}}} =
               TestDataRequestVoice.respond(Map.put(ctx, :id, attempt.id))

      reply(provider, :listener, nil)
      assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
      # Force the room to attempt delivery while the original timer is open.
      if timer = :sys.get_state(ctx.authority).data_event_timer do
        send(ctx.authority, {:timeout, timer, :data_request_delivery})
      end

      assert %{id: id, deadline: expires} = :sys.get_state(ctx.authority).data_wait
      assert {id, expires} == {attempt.id, attempt.deadline}
      assert_status(ctx, attempt, "timeout", true)
      refute_received {:test_agent_runtime_stream, _, _}
    end
  end

  test "a delayed delivery failure cannot consume the timer of another incarnation", ctx do
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    DataWait.failed(%{attempt | incarnation_id: "stale"})
    wait = :sys.get_state(ctx.authority).data_wait
    send(ctx.authority, {:timeout, make_ref(), {:data_window, wait.id, :timeout}})
    assert :sys.get_state(ctx.authority).data_wait == wait
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "duplicates leave the timer alone and a committed result retires the wait", ctx do
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    state = :sys.get_state(ctx.authority)
    assert state.data_wait.id == attempt.id
    assert state.data_wait.deadline == attempt.deadline
    assert :erlang.read_timer(state.data_wait.timer) in 1..120_000
    refute inspect(state.data_wait) =~ "crm"
    assert {:ok, :requested} = DataWait.request(ctx.context)
    assert {:ok, :pending} = DataWait.request(%{ctx.context | tool_call_id: "other"})
    assert :sys.get_state(ctx.authority).data_wait == state.data_wait
    assert {:ok, _} = TestDataRequestVoice.respond(Map.put(ctx, :id, attempt.id))
    assert_receive {:test_agent_runtime_stream, provider, request}, 1_000
    assert JSON.decode!(List.last(request.messages).content)["event"] == "call_variables_updated"
    assert :sys.get_state(ctx.authority).data_wait == nil
    assert :erlang.read_timer(state.data_wait.timer) == false
    DataWait.failed(attempt)
    reply(provider, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
    refute_received {:test_agent_runtime_stream, _, _}
  end

  @tag timeout_seconds: 1
  test "the real timer prompts for a retry once and never spends it automatically", ctx do
    alias Vxpipe.CallEngine.Tool.DataRequest
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    assert DataRequest.result(attempt) == %{"status" => "requested", "retry" => false}
    assert DataRequest.result(:requested) == %{"status" => "requested"}
    assert DataRequest.result(:pending) == %{"status" => "pending"}
    assert_status(ctx, attempt, "timeout", true)
    assert map_size(:sys.get_state(ctx.writer).requests.attempts) == 1

    assert {:dispatch, retry} = DataWait.request(%{ctx.context | tool_call_id: "another"})
    refute retry.id == attempt.id
    assert DataRequest.result(retry) == %{"status" => "requested", "retry" => true}
    DataWait.failed(attempt)
    assert_status(ctx, retry, "timeout", false)
    assert {:ok, :exhausted} = DataWait.request(%{ctx.context | tool_call_id: "no-more"})
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "final delivery failure resumes once and keeps the original response window", ctx do
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    DataWait.failed(attempt)
    DataWait.failed(attempt)
    assert_status(ctx, attempt, "delivery_failed", false)
    assert {:ok, :pending} = DataWait.request(%{ctx.context | tool_call_id: "early"})
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "destination revocation ends the right wait", ctx do
    assert {:dispatch, attempt} = DataWait.request(ctx.context)

    assert :ok =
             GenServer.call(ctx.writer, {:disable_destination, attempt.binding.destination.id})

    assert_status(ctx, attempt, "invalidated", false)
  end

  defp assert_status(ctx, attempt, status, eligible?) do
    assert_receive {:test_agent_runtime_stream, provider, request}, 2_500
    assert :sys.get_state(ctx.authority).data_wait == nil
    latest = List.last(request.messages)
    assert latest.origin == :engine
    assert %{"event" => "data_request_status", "data" => payload} = JSON.decode!(latest.content)
    assert payload["request_id"] == attempt.id
    assert payload["outcome"] == status
    assert payload["retry_eligible"] == eligible?
    reply(provider, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
  end
end
