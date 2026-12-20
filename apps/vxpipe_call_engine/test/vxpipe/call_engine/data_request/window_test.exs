defmodule Vxpipe.CallEngine.DataRequest.WindowTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.CallVariables
  import Vxpipe.CallEngine.DataRequestFixture

  setup tags do
    {writer, context, pin} =
      data_room(evidence: tags[:evidence] || [], retry_mode: tags[:retry_mode] || "agent")

    {:dispatch, attempt} = CallVariables.request_data(writer, context)

    %{
      writer: writer,
      context: context,
      attempt: attempt,
      pin: pin,
      auth: callback(attempt, pin),
      values: %{"customer" => %{"found" => true}}
    }
  end

  test "an early or stale timer cannot wake the agent or spend a retry", ctx do
    assert {:early, remaining} = outcome(ctx, :timeout)
    assert remaining in 1..120_000

    assert :settled =
             CallVariables.data_outcome(ctx.writer, "stale", :timeout, ctx.attempt.activation_id)

    assert :settled = Task.async(fn -> outcome(ctx, :delivery_failed) end) |> Task.await()
    refute_received {:vxpipe_data_request, _}

    assert {:ok, :pending} =
             CallVariables.request_data(ctx.writer, %{ctx.context | tool_call_id: "early"})
  end

  test "one timeout on return, one eligible attempt, then fallback with no automatic retry",
       ctx do
    expire(ctx)
    assert :notified = outcome(ctx, :timeout, "act_return")
    assert_status(ctx, :timeout, "act_return", 1, true)
    assert :settled = outcome(ctx, :timeout)
    assert :settled = outcome(ctx, :delivery_failed)

    assert {:error, :expired} =
             CallVariables.patch(ctx.writer, ctx.auth, ctx.attempt.id, ctx.values)

    assert {:ok, :requested} = CallVariables.request_data(ctx.writer, ctx.context)

    assert {:dispatch, retry} =
             CallVariables.request_data(ctx.writer, %{
               ctx.context
               | activation_id: "act_return",
                 tool_call_id: "again"
             })

    refute retry.id == ctx.attempt.id
    assert :settled = outcome(ctx, :timeout)
    refute_received {:vxpipe_data_request, _}

    ctx = %{ctx | attempt: retry}
    expire(ctx)
    assert :notified = outcome(ctx, :timeout)
    assert_status(ctx, :timeout, "act_return", 0, false)

    assert {:ok, :exhausted} =
             CallVariables.request_data(ctx.writer, %{ctx.context | tool_call_id: "last"})

    refute_received {:vxpipe_data_request, _}
  end

  test "the committed outcome wins even if the acknowledgement and deadline cross", ctx do
    assert {:ok, receipt} = CallVariables.patch(ctx.writer, ctx.auth, ctx.attempt.id, ctx.values)
    assert_receive {:vxpipe_data_request, %{status: :response}}
    expire(ctx)
    assert :settled = outcome(ctx, :timeout)
    assert :settled = outcome(ctx, :delivery_failed)
    assert {:ok, ^receipt} = CallVariables.patch(ctx.writer, ctx.auth, ctx.attempt.id, ctx.values)
    refute_received {:vxpipe_data_request, _}
  end

  test "an ambiguous delivery failure wakes once, keeps the window and allows a decision", ctx do
    assert :notified = outcome(ctx, :delivery_failed)
    assert_status(ctx, :delivery_failed, ctx.attempt.activation_id, 1, false)
    assert :settled = outcome(ctx, :delivery_failed)

    assert {:ok, :pending} =
             CallVariables.request_data(ctx.writer, %{ctx.context | tool_call_id: "early"})

    assert {:ok, _} = CallVariables.patch(ctx.writer, ctx.auth, ctx.attempt.id, ctx.values)
    assert_receive {:vxpipe_data_request, %{status: :response}}
    expire(ctx)
    assert :settled = outcome(ctx, :timeout)
    refute_received {:vxpipe_data_request, _}
  end

  test "a late response withdraws an undelivered transport failure", ctx do
    assert :notified = outcome(ctx, :delivery_failed)
    assert_receive {:vxpipe_data_request, notice}
    assert {:ok, _, token} = CallVariables.data_event(ctx.writer, notice, :prepare)
    assert {:ok, _} = CallVariables.patch(ctx.writer, ctx.auth, ctx.attempt.id, ctx.values)
    assert {:error, :stale} = CallVariables.data_event(ctx.writer, notice, {:accept, token})
    assert_receive {:vxpipe_data_request, %{status: :response}}
  end

  test "a delivery failure reported at the deadline becomes a timeout", ctx do
    expire(ctx)
    assert :notified = outcome(ctx, :delivery_failed)
    assert_status(ctx, :timeout, ctx.attempt.activation_id, 1, true)
    assert :settled = outcome(ctx, :timeout)
  end

  @tag evidence: ["intake"]
  test "a silent edit never loses the separate delivery failure wakeup", ctx do
    assert :notified = outcome(ctx, :delivery_failed)
    edit(ctx)
    assert_status(ctx, :delivery_failed, ctx.attempt.activation_id, 1, false)
    refute_received {:vxpipe_data_request, _}
  end

  @tag evidence: ["intake"]
  test "a delivery failure after silent invalidation still ends the wait", ctx do
    edit(ctx)
    assert :notified = outcome(ctx, :delivery_failed)
    assert_status(ctx, :delivery_failed, ctx.attempt.activation_id, 1, false)
    refute_received {:vxpipe_data_request, _}
  end

  @tag evidence: ["intake"]
  test "disabling a destination after silent invalidation still ends the wait", ctx do
    edit(ctx)
    assert :ok = GenServer.call(ctx.writer, {:disable_destination, ctx.pin.id})
    assert_status(ctx, :invalidated, ctx.attempt.activation_id, 1, false)
    refute_received {:vxpipe_data_request, _}
  end

  @tag evidence: ["intake"]
  test "an ordinary edit cannot wake a pending wait or suppress its eventual timeout", ctx do
    edit(ctx)

    refute_received {:vxpipe_data_request, _}

    assert {:error, :expired} =
             CallVariables.patch(ctx.writer, ctx.auth, ctx.attempt.id, ctx.values)

    expire(ctx)
    assert :notified = outcome(ctx, :timeout)
    assert_status(ctx, :timeout, ctx.attempt.activation_id, 1, true)
    refute_received {:vxpipe_data_request, _}
  end

  test "missing participant failure and absent activation never generate a timeout turn", ctx do
    assert {:ok, %{failed_at: _}} =
             CallVariables.patch(
               ctx.writer,
               %{ctx.auth | recipients: %{}},
               ctx.attempt.id,
               ctx.values
             )

    expire(ctx)
    assert :settled = outcome(ctx, :timeout)

    assert {:dispatch, retry} =
             CallVariables.request_data(ctx.writer, %{ctx.context | tool_call_id: "fresh"})

    ctx = %{ctx | attempt: retry}
    expire(ctx)
    assert :settled = outcome(ctx, :timeout, nil)
    assert :settled = outcome(ctx, :timeout, "act_return")
    refute_received {:vxpipe_data_request, _}
  end

  for reason <- [:timeout, :delivery_failed], accepted? <- [true, false] do
    @reason reason
    @accepted accepted?
    @tag evidence: ["intake"]
    test "revocation replaces #{reason} before dispatch, accepted=#{accepted?}", ctx do
      edit(ctx)
      if @reason == :timeout, do: expire(ctx)
      assert :notified = outcome(ctx, @reason)
      assert_receive {:vxpipe_data_request, notice}

      token =
        if @accepted do
          assert {:ok, _, token} = CallVariables.data_event(ctx.writer, notice, :prepare)
          assert :ok = CallVariables.data_event(ctx.writer, notice, {:accept, token})
          token
        end

      assert :ok = GenServer.call(ctx.writer, {:disable_destination, ctx.pin.id})

      assert {:error, :stale} =
               CallVariables.data_event(
                 ctx.writer,
                 notice,
                 if(token, do: {:accept, token}, else: :prepare)
               )

      assert_status(ctx, :invalidated, ctx.attempt.activation_id, 1, false)
      refute_received {:vxpipe_data_request, _}
    end
  end

  for stage <- [:queued, :accepted, :consumed] do
    @tag evidence: ["intake"], retry_mode: "automatic"
    test "an evidence edit fences a #{stage} automatic timeout without losing the fallback",
         ctx do
      edit_scheduled(ctx, unquote(stage))
    end
  end

  defp edit_scheduled(ctx, stage) do
    expire(ctx)
    assert :notified = outcome(ctx, :timeout)
    assert_receive {:vxpipe_data_request, notice}
    assert notice.retry_scheduled?
    assert {:ok, _, token} = CallVariables.data_event(ctx.writer, notice, :prepare)

    if stage != :queued,
      do: assert(:ok = CallVariables.data_event(ctx.writer, notice, {:accept, token}))

    if stage == :consumed,
      do: assert(:ok = CallVariables.data_event(ctx.writer, notice, {:consumed, token}))

    edit(ctx)
    assert {:error, :stale} = CallVariables.data_event(ctx.writer, notice, {:accept, token})
    if stage != :consumed, do: assert_status(ctx, :timeout, ctx.attempt.activation_id, 1, false)
    refute_received {:vxpipe_data_request, _}

    assert {:error, :stale} =
             CallVariables.request_data(
               ctx.writer,
               Map.merge(ctx.context, %{tool_call_id: "stale", retry_event: notice.event_id})
             )
  end

  @tag evidence: ["intake"]
  test "an edit after the deadline does not withdraw a queued timeout", ctx do
    expire(ctx)
    assert :notified = outcome(ctx, :timeout)
    edit(ctx)
    assert_status(ctx, :timeout, ctx.attempt.activation_id, 1, true)
    refute_received {:vxpipe_data_request, _}
  end

  @tag evidence: ["intake"]
  test "a withdrawn response keeps the original timer and ignores a late worker", ctx do
    assert {:ok, _} = CallVariables.patch(ctx.writer, ctx.auth, ctx.attempt.id, ctx.values)
    assert_receive {:vxpipe_data_request, notice}
    assert {:ok, _, _} = CallVariables.data_event(ctx.writer, notice, :prepare)
    edit(ctx)
    assert {:error, :stale} = CallVariables.data_event(ctx.writer, notice, :prepare)
    assert :settled = outcome(ctx, :delivery_failed)
    refute_received {:vxpipe_data_request, _}
    expire(ctx)
    assert :notified = outcome(ctx, :timeout)
    assert_status(ctx, :timeout, ctx.attempt.activation_id, 1, true)
  end

  @tag evidence: ["intake"]
  test "silent evidence edits after actual dispatch never cause another wake", ctx do
    assert {:ok, _} = CallVariables.patch(ctx.writer, ctx.auth, ctx.attempt.id, ctx.values)
    assert_receive {:vxpipe_data_request, notice}
    assert {:ok, _, token} = CallVariables.data_event(ctx.writer, notice, :prepare)
    assert :ok = CallVariables.data_event(ctx.writer, notice, {:accept, token})
    assert :ok = CallVariables.data_event(ctx.writer, notice, {:consumed, token})
    edit(ctx)
    expire(ctx)
    assert :settled = outcome(ctx, :timeout)
    refute_received {:vxpipe_data_request, _}
  end

  test "a returning participant gets the deadline after failure in their absence", ctx do
    assert :settled = outcome(ctx, :delivery_failed, nil)
    refute_received {:vxpipe_data_request, _}
    expire(ctx)
    assert :notified = outcome(ctx, :timeout, "act_return")
    assert_status(ctx, :timeout, "act_return", 1, true)
  end

  for status <- [:delivery_failed, :timeout] do
    @status status
    test "retiring a consumed #{@status} never causes a second wake", ctx do
      if @status == :timeout, do: expire(ctx)
      assert :notified = outcome(ctx, @status)
      assert_receive {:vxpipe_data_request, notice}
      assert {:ok, _, token} = CallVariables.data_event(ctx.writer, notice, :prepare)
      assert :ok = CallVariables.data_event(ctx.writer, notice, {:accept, token})

      assert {:error, :stale} =
               CallVariables.data_event(ctx.writer, notice, {:consumed, make_ref()})

      assert :ok = CallVariables.data_event(ctx.writer, notice, {:consumed, token})
      assert {:error, :stale} = CallVariables.data_event(ctx.writer, notice, {:accept, token})
      assert :ok = GenServer.call(ctx.writer, {:disable_destination, ctx.pin.id})
      refute_received {:vxpipe_data_request, _}
    end
  end

  for status <- [:delivery_failed, :timeout] do
    @status status
    test "an already dispatched #{@status} wins a race with revocation", ctx do
      if @status == :timeout, do: expire(ctx)
      assert :notified = outcome(ctx, @status)
      assert_receive {:vxpipe_data_request, notice}
      assert {:ok, _, token} = CallVariables.data_event(ctx.writer, notice, :prepare)
      assert :ok = CallVariables.data_event(ctx.writer, notice, {:accept, token})
      assert :ok = GenServer.call(ctx.writer, {:disable_destination, ctx.pin.id})
      assert_receive {:vxpipe_data_request, %{status: :invalidated} = replacement}
      assert :ok = CallVariables.data_event(ctx.writer, notice, {:consumed, token})
      assert {:error, :stale} = CallVariables.data_event(ctx.writer, replacement, :prepare)
    end
  end

  @tag evidence: ["intake"]
  test "a deferred response loses its ticket when the decision becomes stale", ctx do
    assert {:ok, _} = CallVariables.patch(ctx.writer, ctx.auth, ctx.attempt.id, ctx.values)
    assert_receive {:vxpipe_data_request, notice}
    assert {:ok, _, token} = CallVariables.data_event(ctx.writer, notice, :prepare)
    assert :ok = CallVariables.data_event(ctx.writer, notice, {:accept, token})
    edit(ctx)
    assert {:error, :stale} = CallVariables.data_event(ctx.writer, notice, {:accept, token})
    assert {:error, :stale} = CallVariables.data_event(ctx.writer, notice, {:consumed, token})
    expire(ctx)
    assert :notified = outcome(ctx, :timeout)
    assert_status(ctx, :timeout, ctx.attempt.activation_id, 1, true)
  end

  test "an undelivered transport notice withdrawn on handoff preserves the deadline", ctx do
    assert :notified = outcome(ctx, :delivery_failed)
    assert_receive {:vxpipe_data_request, notice}
    assert :ok = CallVariables.data_event(ctx.writer, notice, :withdraw)
    expire(ctx)
    assert :notified = outcome(ctx, :timeout, "act_return")
    assert_status(ctx, :timeout, "act_return", 1, true)
  end

  test "a deferred failure withdrawn after queue acceptance preserves the deadline", ctx do
    assert :notified = outcome(ctx, :delivery_failed)
    assert_receive {:vxpipe_data_request, notice}
    assert {:ok, _, token} = CallVariables.data_event(ctx.writer, notice, :prepare)
    assert :ok = CallVariables.data_event(ctx.writer, notice, {:accept, token})
    assert :ok = CallVariables.data_event(ctx.writer, notice, :withdraw)
    assert {:error, :stale} = CallVariables.data_event(ctx.writer, notice, {:accept, token})
    expire(ctx)
    assert :notified = outcome(ctx, :timeout, "act_return")
    assert_status(ctx, :timeout, "act_return", 1, true)
  end

  for refusal <- [:deferred, :stale] do
    @refusal refusal
    test "a provider #{refusal} after handoff leaves the original deadline for a returning participant",
         ctx do
      alias Vxpipe.CallEngine.RoomAuthority.{State, VariableEvents}
      assert :notified = outcome(ctx, :delivery_failed)
      assert_receive {:vxpipe_data_request, notice}
      assert {:ok, _, token} = CallVariables.data_event(ctx.writer, notice, :prepare)
      assert :ok = CallVariables.data_event(ctx.writer, notice, {:accept, token})
      entry = %VariableEvents{notice: notice, ticket: token}
      timer = :erlang.start_timer(120_000, self(), :deadline)

      state =
        struct(State,
          data_dispatch: {Process.monitor(self()), self(), entry},
          data_deadlines: %{notice.request_id => %{timer: timer}}
        )

      next = VariableEvents.dispatched(state, self(), notice.event_id, @refusal)
      assert Map.has_key?(next.data_deadlines, notice.request_id)
      assert Process.cancel_timer(timer)
      expire(ctx)
      assert :notified = outcome(ctx, :timeout, "act_return")
      assert_status(ctx, :timeout, "act_return", 1, true)
    end
  end

  test "withdrawing a failed delivery after expiry does not resurrect a spent timer", ctx do
    assert :notified = outcome(ctx, :delivery_failed)
    assert_receive {:vxpipe_data_request, notice}
    expire(ctx)
    assert :settled = outcome(ctx, :timeout)
    assert :ok = CallVariables.data_event(ctx.writer, notice, :withdraw)
    assert :settled = outcome(ctx, :timeout, "act_return")
    refute_received {:vxpipe_data_request, _}
  end

  test "a foreground recheck cannot coalesce with a timeout that predates the silent edit", ctx do
    alias Vxpipe.CallEngine.RoomAuthority.{State, DataWait}
    id = ctx.attempt.id
    timer = :erlang.start_timer(120_000, self(), :deadline)

    wait = %DataWait{
      id: id,
      timer: timer,
      deadline: ctx.attempt.deadline,
      participant_id: ctx.attempt.participant_id,
      participant_key: ctx.attempt.participant_key,
      activation_id: ctx.attempt.activation_id
    }

    operation = make_ref()

    state =
      struct(State,
        snapshot: %{incarnation_id: ctx.attempt.incarnation_id},
        data_admissions: %{operation => {:outcome, id, timer, :timeout}},
        data_deadlines: %{id => wait}
      )

    refreshed = DataWait.stale(state, %{notice: %{status: :response}, wait: wait})
    refute refreshed.data_deadlines[id].timer == timer

    assert {:noreply, newest} =
             DataWait.response(refreshed, operation, {[:alias | operation], :settled})

    assert Map.has_key?(newest.data_deadlines, id)
  end

  defp edit(ctx) do
    api = Map.merge(ctx.auth, %{source: :api, principal_id: "key", outputs: ctx.pin.fields})

    assert {:ok, _} =
             CallVariables.patch(ctx.writer, api, "patch", %{"intake" => %{"note" => "edited"}})
  end

  defp expire(ctx) do
    :sys.replace_state(ctx.writer, fn state ->
      put_in(
        state.requests.owners[ctx.attempt.participant_id].lifecycle.deadline,
        System.monotonic_time(:millisecond)
      )
    end)
  end

  defp outcome(ctx, reason), do: outcome(ctx, reason, ctx.attempt.activation_id)

  defp outcome(ctx, reason, activation),
    do: CallVariables.data_outcome(ctx.writer, ctx.attempt.id, reason, activation)

  defp assert_status(ctx, status, activation, remaining, eligible?) do
    assert_receive {:vxpipe_data_request, %{status: ^status, activation_id: ^activation} = notice}
    assert {:ok, input, ticket} = CallVariables.data_event(ctx.writer, notice, :prepare)
    assert :ok = CallVariables.data_event(ctx.writer, notice, {:accept, ticket})
    assert %{"event" => "data_request_status", "data" => data} = JSON.decode!(input.content)
    assert data["request_id"] == ctx.attempt.id
    assert data["outcome"] == Atom.to_string(status)
    assert data["retries_remaining"] == remaining
    assert data["retry_eligible"] == eligible?
  end
end
