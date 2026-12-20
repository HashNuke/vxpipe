defmodule Vxpipe.CallEngine.AgentRuntime.Coordinator do
  @moduledoc false

  use GenServer

  @behaviour Vxpipe.CallEngine.Readiness.Adapter

  alias Vxpipe.AgentRuntime.Event

  alias Vxpipe.CallEngine.AgentRuntime.{
    Readiness
  }

  alias Vxpipe.CallEngine.AgentRuntime.Coordinator.{
    ActiveRequest,
    CompactionUsage,
    Configuration,
    HeldOutput,
    History,
    IdlePause,
    Interruption,
    LiteralOutput,
    ModelUsage,
    OutputSettlement,
    RequestOutcome,
    RequestQueue,
    SourceRetirement,
    State
  }

  alias Vxpipe.CallEngine.Command.SendText
  alias Vxpipe.CallEngine.DataRequest.Notice
  alias Vxpipe.CallEngine.Tool.ConversationAdmission

  @call_timeout 5_000
  @cancel_timeout 1_000

  def start_link(options) do
    genserver_options = Keyword.take(options, [:name])
    coordinator_options = Keyword.delete(options, :name)
    GenServer.start_link(__MODULE__, coordinator_options, genserver_options)
  end

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :activation_id)},
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary
    }
  end

  @impl Vxpipe.CallEngine.Readiness.Adapter
  defdelegate readiness(coordinator), to: Readiness

  @spec respond(GenServer.server(), SendText.t()) ::
          :ok | {:error, :busy | :queue_full | :unavailable}
  def respond(coordinator, %SendText{} = command) do
    GenServer.call(coordinator, {:respond, command}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec generated_greeting(GenServer.server(), SendText.t()) ::
          :ok | {:error, :busy | :unavailable}
  def generated_greeting(coordinator, %SendText{} = command) do
    GenServer.call(coordinator, {:generated_greeting, command}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec fixed_greeting(GenServer.server(), SendText.t(), String.t()) ::
          :ok | {:error, :busy | :unavailable}
  def fixed_greeting(coordinator, %SendText{} = command, text) when is_binary(text) do
    GenServer.call(coordinator, {:fixed_greeting, command, text}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  def data_event(coordinator, entry) do
    GenServer.cast(coordinator, {:data_event, self(), entry})
  end

  def retire_data_event(coordinator, command) do
    GenServer.cast(coordinator, {:retire_data_event, self(), command})
  end

  @spec caller_idle(GenServer.server(), SendText.t()) ::
          :ok | {:error, :busy | :unavailable}
  def caller_idle(coordinator, %SendText{} = command) do
    GenServer.call(coordinator, {:caller_idle, command}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec interrupt(GenServer.server(), [History.identity()]) ::
          {:ok, [SendText.t()]} | {:error, :unavailable}
  def interrupt(coordinator, completed_turn_ids, participant_id \\ nil, connection_id \\ nil)
      when is_list(completed_turn_ids) do
    GenServer.call(
      coordinator,
      {:interrupt, completed_turn_ids, participant_id, connection_id},
      @call_timeout
    )
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  def interrupt_untracked(coordinator, participant_id, connection_id) do
    GenServer.call(
      coordinator,
      {:interrupt_untracked, participant_id, connection_id},
      @call_timeout
    )
  catch
    :exit, _ -> {:error, :unavailable}
  end

  def continuation_active?(coordinator, command) do
    GenServer.call(coordinator, {:continuation_active?, command}, @call_timeout)
  catch
    :exit, _ -> false
  end

  def retire_source(coordinator, participant_id, connection_id \\ nil, visible_commands \\ []) do
    GenServer.call(
      coordinator,
      {:retire_source, participant_id, connection_id, visible_commands},
      @call_timeout
    )
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec settle_output(GenServer.server(), struct(), String.t() | nil) ::
          :ok | :ignored | {:error, :unavailable}
  def settle_output(coordinator, command, text) do
    GenServer.call(coordinator, {:settle_output, command, text}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @doc """
  Returns a bounded provisional description of in-flight audio for model context.

  Never blocks the caller on session or worker work; returns nil when no
  output is outstanding or the coordinator is unavailable.
  """
  @spec in_flight_audio(GenServer.server(), map(), timeout()) :: map() | nil
  def in_flight_audio(coordinator, correlation, timeout) do
    GenServer.call(coordinator, {:in_flight_audio, correlation}, timeout)
  catch
    :exit, _reason -> nil
  end

  @impl true
  def init(options) do
    case Configuration.new(options) do
      {:ok, state} -> {:ok, state}
      {:error, :invalid_configuration} -> {:stop, :invalid_configuration}
    end
  end

  @impl true
  def handle_call(:readiness_binding, _from, state) do
    {:reply, Readiness.binding(state), state}
  end

  def handle_call({:settle_output, command, text}, _from, state) do
    case OutputSettlement.settle(state, command, text) do
      {:ok, state} ->
        case HeldOutput.release(state, command, &finish_or_hold/2) do
          {:stop, reason, state} -> {:stop, reason, {:error, :unavailable}, state}
          state -> {:reply, :ok, RequestQueue.start_next(state)}
        end

      :ignored ->
        {:reply, :ignored, state}

      {:error, :unavailable} = error ->
        {:reply, error, state}
    end
  end

  def handle_call({:in_flight_audio, correlation}, _from, state) do
    {:reply, OutputSettlement.in_flight_description(state, correlation), state}
  end

  def handle_call({:respond, command}, _from, %State{pending_literal: literal} = state)
      when not is_nil(literal), do: RequestQueue.enqueue(command, state)

  def handle_call({:respond, command}, _from, %State{awaiting_output: pending} = state)
      when not is_nil(pending), do: RequestQueue.enqueue(command, state)

  def handle_call({:respond, command}, _from, %State{current: nil, idle_pause: pause} = state)
      when not is_nil(pause) do
    case RequestQueue.enqueue(command, state) do
      {:reply, :ok, state} -> {:reply, :ok, RequestQueue.start_next(state)}
      reply -> reply
    end
  end

  def handle_call(
        {:respond, command},
        _from,
        %State{current: nil, completion_deferred?: true} = state
      ) do
    state = %{state | completion_deferred?: false}

    case RequestQueue.admit(command, state) do
      {:ok, state} -> {:reply, :ok, state}
      {:held, state} -> {:reply, :ok, RequestQueue.start_next(state)}
      {:error, :unavailable} -> {:reply, {:error, :unavailable}, state}
    end
  end

  def handle_call({:respond, command}, _from, %State{current: nil} = state) do
    case RequestQueue.start_completion(state) do
      {:ok, state} ->
        respond_while_current(command, state)

      {:held, state} ->
        {:reply, {:error, :busy}, state}

      {:empty, state} ->
        case RequestQueue.admit(command, state) do
          {:ok, state} -> {:reply, :ok, state}
          {:held, state} -> {:reply, :ok, state}
          {:error, :unavailable} -> {:reply, {:error, :unavailable}, state}
        end

      {:error, :unavailable} ->
        {:reply, {:error, :unavailable}, state}
    end
  end

  def handle_call({:respond, command}, _from, %State{} = state) do
    respond_while_current(command, state)
  end

  def handle_call(
        {:generated_greeting, command},
        _from,
        %State{current: nil, awaiting_output: nil, pending_literal: nil} = state
      ) do
    case ActiveRequest.start_greeting(command, State.request_options(state)) do
      {:ok, current} -> {:reply, :ok, RequestQueue.put_current(state, current)}
      {:error, :unavailable} -> {:reply, {:error, :unavailable}, state}
    end
  end

  def handle_call({:generated_greeting, _command}, _from, %State{} = state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call(
        {:fixed_greeting, command, text},
        _from,
        %State{current: nil, awaiting_output: nil, pending_literal: nil} = state
      ) do
    case LiteralOutput.start(state, command, text, :greeting) do
      {:ok, state} -> {:reply, :ok, state}
      {:error, _} -> {:reply, {:error, :unavailable}, state}
    end
  end

  def handle_call({:fixed_greeting, _command, _text}, _from, %State{} = state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call(
        {:caller_idle, command},
        _from,
        %State{current: nil, awaiting_output: nil, pending_literal: nil} = state
      ) do
    case ActiveRequest.start_caller_idle(command, State.request_options(state)) do
      {:ok, current} -> {:reply, :ok, RequestQueue.put_current(state, current)}
      {:error, :unavailable} -> {:reply, {:error, :unavailable}, state}
    end
  end

  def handle_call({:caller_idle, _command}, _from, %State{} = state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call({:continuation_active?, command}, _from, state) do
    active? =
      state.history_mode != :host_settled or
        match?(%{command: ^command}, state.current) or
        match?(%{command: ^command}, state.awaiting_output)

    {:reply, active?, state}
  end

  def handle_call(
        {:interrupt_untracked, participant_id, connection_id},
        _from,
        %State{history_mode: :host_settled} = state
      ) do
    matches? = fn command ->
      is_struct(command, Vxpipe.CallEngine.Command.ContinueAgent) and
        command.participant_id == participant_id and command.connection_id == connection_id
    end

    with {:ok, state} <- SourceRetirement.cancel(state, matches?, @cancel_timeout),
         :ok <-
           Vxpipe.CallEngine.Tool.InvocationRegistry.update_source(
             state.invocation_registry,
             participant_id,
             connection_id,
             :interrupt
           ),
         {:ok, state} <- SourceRetirement.settle(state, matches?, [], &finish_or_hold/2) do
      {:reply, :ok, state}
    else
      {:stop, reason, state} -> {:stop, reason, {:error, :unavailable}, state}
      {:error, :unavailable} -> {:reply, {:error, :unavailable}, state}
    end
  end

  def handle_call({:interrupt_untracked, _, _}, _from, state), do: {:reply, :ok, state}

  def handle_call({:retire_source, participant_id, connection_id, visible}, _from, state) do
    retired? = fn command ->
      command.participant_id == participant_id and
        (is_nil(connection_id) or command.connection_id == connection_id)
    end

    state =
      if state.pending_literal && retired?.(state.pending_literal.command),
        do: LiteralOutput.cancel(state),
        else: state

    pending = :queue.filter(&(not retired?.(&1)), state.pending)
    state = %{state | pending: pending}

    with {:ok, state} <- SourceRetirement.cancel(state, retired?, @cancel_timeout),
         :ok <-
           Vxpipe.CallEngine.Tool.InvocationRegistry.update_source(
             state.invocation_registry,
             participant_id,
             connection_id,
             :detach
           ),
         {:ok, state} <- SourceRetirement.settle(state, retired?, visible, &finish_or_hold/2) do
      {:reply, :ok, RequestQueue.start_next(state)}
    else
      {:stop, reason, state} -> {:stop, reason, {:error, :unavailable}, state}
      {:error, :unavailable} -> {:reply, {:error, :unavailable}, state}
    end
  end

  def handle_call(
        {:interrupt, completed_turn_ids, participant_id, connection_id},
        _from,
        %State{} = state
      ) do
    case Interruption.apply(state, completed_turn_ids, @cancel_timeout) do
      {:ok, interrupted, state} ->
        if is_binary(participant_id) do
          :ok =
            Vxpipe.CallEngine.Tool.InvocationRegistry.update_source(
              state.invocation_registry,
              participant_id,
              connection_id,
              :interrupt
            )
        end

        {:reply, {:ok, interrupted}, state}

      {:error, :unavailable, state} ->
        {:stop, :interruption_failed, {:error, :unavailable}, state}
    end
  end

  defp respond_while_current(command, state) do
    case ConversationAdmission.decide(state.invocation_registry) do
      :admit ->
        RequestQueue.enqueue(command, state)

      :hold ->
        {:ok, state} =
          LiteralOutput.start(state, command, ConversationAdmission.holding_response(), :hold)

        {:reply, :ok, state}

      {:error, :unavailable} ->
        {:reply, {:error, :unavailable}, state}
    end
  end

  @impl true

  def handle_cast({:data_event, room, entry}, %State{owner: room} = state) do
    notice = entry.notice

    cond do
      state.activation_id != notice.activation_id or
          state.agent_participant_id != notice.participant_id ->
        send(room, {:vxpipe_data_dispatch, self(), notice.event_id, :stale})
        {:noreply, state}

      MapSet.member?(state.data_events, notice.event_id) ->
        send(room, {:vxpipe_data_dispatch, self(), notice.event_id, :stale})
        {:noreply, state}

      state.current != nil or state.awaiting_output != nil or state.held_output != nil or
        state.pending_literal != nil or state.idle_pause != nil or
          not :queue.is_empty(state.pending) ->
        send(room, {:vxpipe_data_dispatch, self(), notice.event_id, :deferred})
        {:noreply, state}

      true ->
        case ActiveRequest.start_platform(
               entry.command,
               entry.input,
               State.request_options(state),
               Notice.scheduled?(notice)
             ) do
          {:ok, current} ->
            send(room, {:vxpipe_data_dispatch, self(), notice.event_id, :started})
            next = %{state | data_events: MapSet.put(state.data_events, notice.event_id)}
            {:noreply, RequestQueue.put_current(next, current)}

          {:error, _} ->
            send(room, {:vxpipe_data_dispatch, self(), notice.event_id, :deferred})
            {:noreply, state}
        end
    end
  end

  def handle_cast({:retire_data_event, room, command}, %State{owner: room} = state) do
    selected? = &(&1 == command)

    with {:ok, next} <- SourceRetirement.cancel(state, selected?, @cancel_timeout),
         {:ok, next} <- SourceRetirement.settle(next, selected?, [], &finish_or_hold/2) do
      {:noreply, RequestQueue.start_next(next)}
    end
  end

  def handle_cast({:agent_playback_started, room, command_id}, %State{owner: room} = state) do
    {:noreply, OutputSettlement.playback_started(state, command_id)}
  end

  def handle_cast(_stale, state), do: {:noreply, state}

  @impl true
  def handle_info({:vxpipe_idle_armed, owner, token, context}, %State{owner: owner} = state) do
    {:noreply, IdlePause.arm(state, token, context)}
  end

  def handle_info({:vxpipe_idle_expired, owner, token, command}, %State{owner: owner} = state) do
    {:noreply, state |> IdlePause.expire(token, command) |> RequestQueue.start_next()}
  end

  def handle_info({:vxpipe_idle_cancelled, owner, token}, %State{owner: owner} = state) do
    {:noreply, state |> IdlePause.cancel(token) |> RequestQueue.start_next()}
  end

  def handle_info(
        {:vxpipe_tool_completion_available, _registry, _invocation_id},
        %State{current: nil, completion_deferred?: true} = state
      ) do
    {:noreply, state}
  end

  def handle_info(
        {:agent_runtime_event, %Event{kind: :request_started, correlation: correlation}},
        %State{
          current: %ActiveRequest{
            kind: {:completion, continuation},
            correlation: correlation,
            continuation_started?: false
          }
        } = state
      ) do
    if state.held_output do
      held = %{state.held_output | continuation_started?: true}

      {:noreply,
       %{
         state
         | held_output: held,
           current: ActiveRequest.mark_continuation_started(state.current)
       }}
    else
      send(
        state.owner,
        {:vxpipe_capability_continuation_started, self(), continuation.command}
      )

      {:noreply, %{state | current: ActiveRequest.mark_continuation_started(state.current)}}
    end
  end

  def handle_info(
        {:agent_runtime_event,
         %Event{kind: :context_compaction_usage, correlation: correlation, data: data}},
        %State{current: %ActiveRequest{correlation: correlation}} = state
      ) do
    {:noreply, CompactionUsage.record(state, correlation, data)}
  end

  def handle_info(
        {:agent_runtime_event, %Event{kind: :model_attempt_started, correlation: correlation}},
        %State{} = state
      ) do
    {:noreply, ModelUsage.start(state, correlation)}
  end

  def handle_info(
        {:agent_runtime_event, %Event{kind: :model_attempt_failed, correlation: correlation}},
        %State{} = state
      ) do
    {:noreply, ModelUsage.record(state, correlation, %{}, :failed)}
  end

  def handle_info(
        {:agent_runtime_event, %Event{kind: :model_usage, correlation: correlation, data: data}},
        %State{} = state
      ) do
    {:noreply, ModelUsage.record(state, correlation, data, Map.get(data, :outcome, :succeeded))}
  end

  def handle_info(
        {:agent_runtime_event, %Event{kind: kind, correlation: correlation}},
        %State{} = state
      )
      when kind in [:response_completed, :request_failed, :request_cancelled] do
    {:noreply, ModelUsage.complete(state, correlation, usage_outcome(kind))}
  end

  def handle_info(
        {:timeout, timer, :deferred_hold_deadline},
        %State{pending_literal: %{timer: timer}} = state
      ) do
    {:noreply, state |> LiteralOutput.finish({:error, :timeout}) |> RequestQueue.start_next()}
  end

  def handle_info({ref, verdict}, %State{pending_literal: %{task: %Task{ref: ref}}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, state |> LiteralOutput.finish(verdict) |> RequestQueue.start_next()}
  end

  def handle_info(
        {:DOWN, ref, :process, _, _},
        %State{pending_literal: %{task: %Task{ref: ref}}} = state
      ) do
    {:noreply, state |> LiteralOutput.finish({:error, :unavailable}) |> RequestQueue.start_next()}
  end

  def handle_info(
        {reference, verdict},
        %State{
          current: %ActiveRequest{phase: :before_turn, task: %Task{ref: reference}} = request
        } = state
      ) do
    Process.demonitor(reference, [:flush])

    case ActiveRequest.submit_checked(request, verdict, State.request_options(state)) do
      {:ok, current} -> {:noreply, %{state | current: current}}
      {:error, :unavailable} -> finish_or_hold(state, {:result, {:error, :guardrail_unavailable}})
    end
  end

  def handle_info(
        {reference, {:error, reason}},
        %State{current: %ActiveRequest{phase: :session, task: %Task{ref: reference}}} = state
      )
      when reason in [:input_revoked, :request_expired] do
    Process.demonitor(reference, [:flush])
    # Session rejected the request before admitting input or creating a history receipt.
    state = put_in(state.current.phase, :before_turn)
    failure = if reason == :request_expired, do: :provider_timeout, else: :guardrail_unavailable
    finish_or_hold(state, {:failure, failure})
  end

  def handle_info(
        {reference, result},
        %State{current: %ActiveRequest{task: %Task{ref: reference}}} = state
      ) do
    Process.demonitor(reference, [:flush])
    state = put_in(state.current.proposed_speech, OutputSettlement.proposed_speech(result))

    finish_or_hold(state, {:result, result})
  end

  def handle_info(
        {:DOWN, reference, :process, _pid, _reason},
        %State{current: %ActiveRequest{task: %Task{ref: reference}}} = state
      ) do
    finish_or_hold(state, {:failure, :provider_unavailable})
  end

  def handle_info(
        {:vxpipe_tool_completion_available, registry, _invocation_id},
        %State{current: nil} = state
      ) do
    if current_registry?(registry, state) do
      {:noreply, RequestQueue.start_next(state)}
    else
      {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp transition(:advance, state),
    do:
      {:noreply,
       state |> OutputSettlement.await() |> Map.put(:current, nil) |> RequestQueue.start_next()}

  defp transition({:advance, {:completed, command, correlation}}, state) do
    history = History.record(state.history, command, correlation)

    {:noreply,
     state
     |> OutputSettlement.await()
     |> Map.put(:current, nil)
     |> Map.put(:history, history)
     |> RequestQueue.start_next()}
  end

  defp transition({:stop, reason}, state), do: {:stop, reason, %{state | current: nil}}

  defp current_registry?(registry, state) when is_pid(registry) do
    GenServer.whereis(state.invocation_registry) == registry
  rescue
    _exception -> false
  end

  defp current_registry?(_registry, _state), do: false

  defp finish_or_hold(%State{held_output: %HeldOutput{} = held} = state, final) do
    {:noreply, %{state | held_output: %{held | final: final}}}
  end

  defp finish_or_hold(state, {:result, result}) do
    state.current
    |> RequestOutcome.finish(result, State.request_outcome_options(state))
    |> transition(state)
  end

  defp finish_or_hold(state, {:failure, reason}) do
    state.current
    |> RequestOutcome.fail_uncommitted(reason, State.request_outcome_options(state))
    |> transition(state)
  end

  defp usage_outcome(:response_completed), do: :succeeded
  defp usage_outcome(:request_failed), do: :failed
  defp usage_outcome(:request_cancelled), do: :cancelled
end
