defmodule Vxpipe.CallEngine.Tool.InvocationRegistry do
  @moduledoc false

  use GenServer

  @behaviour Vxpipe.CallEngine.Readiness.Adapter

  alias Vxpipe.CallEngine.Readiness.Resource

  alias Vxpipe.CallEngine.Tool.{
    Context,
    Hangup,
    InvocationBinding,
    InvocationCompletion,
    InvocationConfig,
    InvocationLifecycle,
    InvocationRecord,
    InvocationSubmission,
    InvocationSupervisor,
    InvocationTelemetry,
    InvocationUsage
  }

  alias Vxpipe.CallEngine.Tool.InvocationRegistry.State

  @call_timeout 1_000

  def start_link(options) do
    genserver_options = Keyword.take(options, [:name])
    GenServer.start_link(__MODULE__, options, genserver_options)
  end

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :activation_id)},
      start: {__MODULE__, :start_link, [options]}
    }
  end

  @spec submit(GenServer.server(), InvocationBinding.t(), map(), Context.t(), String.t()) ::
          {:accepted, :blocking | :non_blocking}
          | {:error, :rejected | :saturated | :unavailable}
  def submit(registry, binding, arguments, context, invocation_id) do
    with {:ok, submission} <- InvocationSubmission.new(binding, arguments, context, invocation_id) do
      admission_deadline = System.monotonic_time(:millisecond) + @call_timeout
      call_with_reconciliation(registry, submission, admission_deadline)
    else
      {:error, _reason} -> {:error, :rejected}
    end
  end

  @spec snapshot(GenServer.server(), timeout()) ::
          {:ok, [Vxpipe.CallEngine.Tool.InvocationStatus.t()]} | {:error, :unavailable}
  def snapshot(registry, timeout \\ @call_timeout) do
    safe_call(registry, :snapshot, timeout)
  end

  def update_source(registry, participant_id, connection_id, operation)
      when operation in [:detach, :interrupt, :resume] do
    safe_call(registry, {:update_source, participant_id, connection_id, operation}, @call_timeout)
  end

  def take_hold(registry, lease) do
    safe_call(registry, {:take_hold, lease.invocation_id, lease.lease_id}, @call_timeout)
  end

  def hold_source(registry, participant_id, connection_id, text, revision)
      when is_binary(text) and is_integer(revision) do
    safe_call(
      registry,
      {:update_source, participant_id, connection_id, {:held, text, revision}},
      @call_timeout
    )
  end

  @spec running_execution(GenServer.server(), String.t()) ::
          {:ok, InvocationRecord.running_execution()} | {:error, :unavailable}
  def running_execution(registry, invocation_id)
      when is_binary(invocation_id) and invocation_id != "" and byte_size(invocation_id) <= 256 do
    safe_call(registry, {:running_execution, invocation_id})
  end

  def running_execution(_registry, _invocation_id), do: {:error, :unavailable}

  @doc """
  Observes an ordinary invocation outcome without leasing or consuming it.

  Preserves original correlation and caller-turn admission: unlike `lease_next`,
  this never changes registry state, so nonblocking continuations still go
  through the coordinator's completion lease path.
  """
  @spec peek_completion(GenServer.server(), String.t()) ::
          {:ok, :running | {:ok, term()} | {:error, term()} | :consumed}
          | {:error, :unknown | :unavailable}
  def peek_completion(registry, invocation_id)
      when is_binary(invocation_id) and invocation_id != "" and byte_size(invocation_id) <= 256 do
    safe_call(registry, {:peek_completion, invocation_id})
  end

  def peek_completion(_registry, _invocation_id), do: {:error, :unavailable}

  @doc false
  @spec check_new_id(GenServer.server(), String.t()) :: :ok | {:error, :rejected | :unavailable}
  def check_new_id(registry, invocation_id),
    do: safe_call(registry, {:check_new_id, invocation_id})

  @impl Vxpipe.CallEngine.Readiness.Adapter
  def readiness(registry) do
    with {:ok, resource, status, supervisor} <- safe_call(registry, :readiness),
         %{active: _active} <- DynamicSupervisor.count_children(supervisor) do
      {:ok, resource, status}
    else
      _unavailable -> {:error, :unavailable}
    end
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec lease_next(GenServer.server(), String.t()) ::
          {:ok, Vxpipe.CallEngine.Tool.CompletionLease.t()}
          | {:error, :empty | :unavailable}
  def lease_next(registry, consumer_id) when is_binary(consumer_id) and consumer_id != "" do
    safe_call(registry, {:lease_next, consumer_id})
  end

  def lease_next(_registry, _consumer_id), do: {:error, :unavailable}

  @spec lease_for_model(GenServer.server(), String.t()) ::
          {:ok, Vxpipe.CallEngine.Tool.CompletionLease.t()}
          | {:error, :empty | :held | :unavailable}
  def lease_for_model(registry, consumer_id) when is_binary(consumer_id) and consumer_id != "" do
    safe_call(registry, {:lease_for_model, consumer_id})
  end

  def lease_for_model(_registry, _consumer_id), do: {:error, :unavailable}

  @spec hold_accepted_hangup(GenServer.server(), String.t(), pid()) ::
          :ok | {:error, :unavailable}
  def hold_accepted_hangup(registry, invocation_id, worker) do
    case safe_call(registry, {:hold_accepted_hangup, invocation_id, worker}) do
      :ok ->
        :ok

      {:error, :unavailable} = error ->
        # The registry can receive the reservation after the bounded call times out.
        resume_after_announcement(registry, invocation_id)
        error
    end
  end

  @spec resume_after_announcement(GenServer.server(), String.t()) :: :ok
  def resume_after_announcement(registry, invocation_id),
    do: GenServer.cast(registry, {:resume_after_announcement, invocation_id})

  @spec release_completion(GenServer.server(), String.t(), reference()) ::
          :ok | {:error, :unavailable}
  def release_completion(registry, invocation_id, lease_id)
      when is_binary(invocation_id) and is_reference(lease_id) do
    safe_call(registry, {:release_completion, invocation_id, lease_id})
  end

  def release_completion(_registry, _invocation_id, _lease_id), do: {:error, :unavailable}

  @spec acknowledge_completion(GenServer.server(), String.t(), reference()) ::
          :ok | {:error, :unavailable}
  def acknowledge_completion(registry, invocation_id, lease_id)
      when is_binary(invocation_id) and is_reference(lease_id) do
    safe_call(registry, {:acknowledge_completion, invocation_id, lease_id})
  end

  def acknowledge_completion(_registry, _invocation_id, _lease_id),
    do: {:error, :unavailable}

  @impl true
  def init(options) do
    with {:ok, state} <- configuration(options) do
      {:ok, state}
    else
      _invalid -> {:stop, :invalid_configuration}
    end
  end

  @impl true
  def handle_cast({:resume_after_announcement, id}, state) do
    resumed = State.resume_after_announcement(state, id)
    if resumed != state, do: notify_completion(resumed, id)
    {:noreply, resumed}
  end

  @impl true
  def handle_call(:readiness, _from, %{readiness_resource: nil} = state) do
    {:reply, {:error, :unavailable}, state}
  end

  def handle_call(:readiness, _from, state) do
    {:reply, {:ok, state.readiness_resource, :ready, state.invocation_supervisor}, state}
  end

  def handle_call(
        {:submit, %InvocationSubmission{} = submission, admission_deadline},
        _from,
        state
      )
      when is_integer(admission_deadline) do
    case State.submission_outcome(state, submission) do
      {:accepted, mode} ->
        {:reply, {:accepted, mode}, state}

      {:error, :rejected} ->
        {:reply, {:error, :rejected}, state}

      {:error, :unavailable} ->
        if admission_open?(admission_deadline) do
          start_invocation(submission, state, admission_deadline)
        else
          InvocationTelemetry.admission(
            :unavailable,
            State.size(state),
            state.maximum_invocations
          )

          {:reply, {:error, :unavailable}, state}
        end
    end
  end

  def handle_call({:submission_outcome, %InvocationSubmission{} = submission}, _from, state) do
    {:reply, State.submission_outcome(state, submission), state}
  end

  def handle_call({:take_hold, id, lease_id}, _from, state) do
    case state.records[id] do
      %{
        status: :completion_admitted,
        lease: %{lease_id: ^lease_id},
        source_state: {:held, text, revision}
      } ->
        {:reply, {:ok, text, revision}, put_in(state.records[id].source_state, :consumed)}

      _ ->
        {:reply, {:error, :retired}, state}
    end
  end

  def handle_call({:update_source, participant_id, connection_id, operation}, _from, state) do
    # A single hold message cannot safely promise multiple independent replies.
    operation =
      if match?({:held, _, _}, operation) and
           Enum.count(state.records, fn {_, record} -> record.conversation_mode == :blocking end) !=
             1, do: :skip, else: operation

    records =
      Map.new(state.records, fn {id, record} ->
        context = record.submission.context

        if context.source_participant_id == participant_id and
             (is_nil(connection_id) or context.connection_id == connection_id) do
          {id, InvocationRecord.update_source(record, operation)}
        else
          {id, record}
        end
      end)

    {:reply, :ok, %{state | records: records}}
  end

  def handle_call(:snapshot, _from, state) do
    {:reply, {:ok, State.statuses(state)}, state}
  end

  def handle_call({:running_execution, invocation_id}, _from, state) do
    reply =
      case State.fetch(state, invocation_id) do
        {:ok, record} -> InvocationRecord.running_execution(record, state.completion_target)
        :error -> {:error, :unavailable}
      end

    {:reply, reply, state}
  end

  def handle_call({:peek_completion, invocation_id}, _from, state) do
    reply =
      case State.fetch(state, invocation_id) do
        {:ok, %{status: :running}} ->
          {:ok, :running}

        {:ok, %{completion: %{outcome: outcome}}} when not is_nil(outcome) ->
          {:ok, outcome}

        {:ok, _record} ->
          {:error, :unknown}

        :error ->
          case Map.fetch(state.consumed, invocation_id) do
            {:ok, disposition} -> {:ok, disposition}
            :error -> {:error, :unknown}
          end
      end

    {:reply, reply, state}
  end

  def handle_call({:check_new_id, invocation_id}, _from, state) do
    known? =
      State.consumed?(state, invocation_id) or match?({:ok, _}, State.fetch(state, invocation_id))

    {:reply, if(known?, do: {:error, :rejected}, else: :ok), state}
  end

  def handle_call({:hold_accepted_hangup, invocation_id, worker}, _from, state) do
    with {:ok, %{worker: ^worker, model_hold: :announcement} = record} <-
           State.fetch(state, invocation_id),
         {:ok, %{binding: %{handler: {:platform, Hangup}}}} <-
           InvocationRecord.running_execution(record, state.completion_target) do
      {:reply, :ok, State.replace(state, %{record | model_hold: :room_hangup})}
    else
      _stale -> {:reply, {:error, :unavailable}, state}
    end
  end

  def handle_call({:lease_for_model, consumer_id}, _from, state) do
    if State.model_held?(state),
      do: {:reply, {:error, :held}, state},
      else: lease_available(state, consumer_id)
  end

  def handle_call({:lease_next, consumer_id}, _from, state),
    do: lease_available(state, consumer_id)

  def handle_call({:release_completion, invocation_id, lease_id}, _from, state) do
    with {:ok, record} <- State.fetch(state, invocation_id),
         {:ok, record} <- InvocationRecord.release(record, lease_id) do
      state = State.replace(state, record)

      InvocationTelemetry.handoff(
        :queued,
        State.completion_depth(state),
        state.maximum_invocations
      )

      notify_completion(state, invocation_id)
      {:reply, :ok, state}
    else
      _missing_or_stale -> {:reply, {:error, :unavailable}, state}
    end
  end

  def handle_call({:acknowledge_completion, invocation_id, lease_id}, _from, state) do
    with {:ok, record} <- State.fetch(state, invocation_id),
         true <- InvocationRecord.leased_by?(record, lease_id) do
      state = State.consume(state, record)

      InvocationTelemetry.handoff(
        :consumed,
        State.completion_depth(state),
        state.maximum_invocations
      )

      {:reply, :ok, state}
    else
      _missing_or_stale -> {:reply, {:error, :unavailable}, state}
    end
  end

  @impl true
  def handle_info(
        {:vxpipe_tool_invocation_finished, worker, %InvocationCompletion{} = completion},
        state
      ) do
    case State.fetch(state, completion.invocation_id) do
      {:ok, %InvocationRecord{worker: ^worker, monitor: monitor} = record}
      when is_reference(monitor) ->
        Process.demonitor(monitor, [:flush])

        case InvocationRecord.finish(record, completion) do
          {:ok, record} ->
            state = State.finish(state, record)

            InvocationTelemetry.settled(record)

            InvocationTelemetry.handoff(
              :queued,
              State.completion_depth(state),
              state.maximum_invocations
            )

            InvocationLifecycle.settled(
              state.lifecycle_target,
              state.completion_target,
              record
            )

            InvocationUsage.settled(
              record,
              state.usage_target,
              state.completion_target
            )

            notify_completion(state, record.invocation_id)
            {:noreply, state}

          {:error, :stale_completion} ->
            {:noreply, state}
        end

      _stale_or_missing ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, monitor, :process, _worker, _reason}, state) do
    case State.find_by_monitor(state, monitor) do
      {:ok, record} ->
        completion = InvocationRecord.failed_completion(record)
        {:ok, record} = InvocationRecord.finish(record, completion)
        state = State.finish(state, record)
        InvocationTelemetry.terminated(record)

        InvocationTelemetry.handoff(
          :queued,
          State.completion_depth(state),
          state.maximum_invocations
        )

        InvocationLifecycle.settled(state.lifecycle_target, state.completion_target, record)
        InvocationUsage.settled(record, state.usage_target, state.completion_target)
        notify_completion(state, record.invocation_id)
        {:noreply, state}

      :error ->
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp lease_available(state, consumer_id) do
    case State.next_terminal(state) do
      {:ok, record} ->
        lease_id = make_ref()
        {:ok, record, lease} = InvocationRecord.lease(record, consumer_id, lease_id)
        {:reply, {:ok, lease}, State.replace(state, record)}

      :empty ->
        {:reply, {:error, :empty}, state}
    end
  end

  defp start_invocation(submission, state, admission_deadline) do
    if State.full?(state) do
      InvocationTelemetry.admission(
        :saturated,
        State.size(state),
        state.maximum_invocations
      )

      {:reply, {:error, :saturated}, state}
    else
      start_available_invocation(submission, state, admission_deadline)
    end
  end

  defp start_available_invocation(submission, state, admission_deadline) do
    timeout_ms = InvocationConfig.for_invocation(submission, state.invocation_timeout_ms)

    options = [
      invocation_id: submission.invocation_id,
      binding: submission.binding,
      arguments: submission.arguments,
      context: submission.context,
      reply_to: self(),
      timeout_ms: timeout_ms,
      maximum_result_bytes: state.maximum_result_bytes
    ]

    case InvocationSupervisor.prepare_invocation(state.invocation_supervisor, options) do
      {:ok, worker} ->
        monitor = Process.monitor(worker)
        # The worker starts its timer in begin/2. This earlier bound remains
        # conservative even when admission or scheduling consumes part of it.
        deadline_ms = System.monotonic_time(:millisecond) + timeout_ms
        record = InvocationRecord.new(submission, worker, monitor, deadline_ms)

        case begin_prepared_invocation(worker, admission_deadline) do
          :ok ->
            record =
              InvocationUsage.started(
                record,
                state.usage,
                state.usage_target,
                state.completion_target
              )

            state = State.add(state, record)

            InvocationTelemetry.admission(
              :accepted,
              State.size(state),
              state.maximum_invocations
            )

            InvocationLifecycle.accepted(
              state.lifecycle_target,
              state.completion_target,
              submission
            )

            {:reply, {:accepted, submission.conversation_mode}, state}

          {:error, _reason} ->
            Process.demonitor(monitor, [:flush])
            _ = DynamicSupervisor.terminate_child(state.invocation_supervisor, worker)

            InvocationTelemetry.admission(
              :start_failed,
              State.size(state),
              state.maximum_invocations
            )

            {:reply, {:error, :unavailable}, state}
        end

      {:error, :max_children} ->
        InvocationTelemetry.admission(
          :saturated,
          State.size(state),
          state.maximum_invocations
        )

        {:reply, {:error, :saturated}, state}

      {:error, _reason} ->
        InvocationTelemetry.admission(
          :unavailable,
          State.size(state),
          state.maximum_invocations
        )

        {:reply, {:error, :unavailable}, state}
    end
  end

  defp begin_prepared_invocation(worker, admission_deadline) do
    if admission_open?(admission_deadline) do
      InvocationSupervisor.begin_invocation(worker, admission_deadline)
    else
      {:error, :unavailable}
    end
  end

  defp configuration(options) do
    with {:ok, options} <-
           Keyword.validate(options, [
             :activation_id,
             :participant_id,
             :name,
             :invocation_supervisor,
             :completion_target,
             :lifecycle_target,
             :usage_target,
             :maximum_invocations,
             :maximum_consumed_invocations,
             :invocation_timeout_ms,
             :maximum_result_bytes,
             :usage
           ]),
         activation_id when is_binary(activation_id) and activation_id != "" <-
           Keyword.get(options, :activation_id),
         participant_id when is_nil(participant_id) or is_binary(participant_id) <-
           Keyword.get(options, :participant_id),
         true <- participant_id != "",
         {:ok, invocation_supervisor} <-
           server_pid(Keyword.get(options, :invocation_supervisor)),
         {:ok, completion_target} <-
           server_pid(Keyword.get(options, :completion_target)),
         lifecycle_target when is_nil(lifecycle_target) or is_pid(lifecycle_target) <-
           Keyword.get(options, :lifecycle_target),
         {:ok, usage_target} <- usage_target(options, lifecycle_target),
         maximum_invocations when is_integer(maximum_invocations) and maximum_invocations > 0 <-
           Keyword.get(options, :maximum_invocations),
         maximum_consumed when is_integer(maximum_consumed) and maximum_consumed > 0 <-
           Keyword.get(options, :maximum_consumed_invocations),
         invocation_timeout_ms
         when is_integer(invocation_timeout_ms) and invocation_timeout_ms > 0 <-
           Keyword.get(options, :invocation_timeout_ms),
         maximum_result_bytes
         when is_integer(maximum_result_bytes) and maximum_result_bytes > 0 <-
           Keyword.get(options, :maximum_result_bytes),
         {:ok, usage} <- InvocationUsage.configuration(Keyword.get(options, :usage)) do
      {:ok,
       %State{
         invocation_supervisor: invocation_supervisor,
         completion_target: completion_target,
         lifecycle_target: lifecycle_target,
         usage_target: usage_target,
         maximum_invocations: maximum_invocations,
         maximum_consumed_invocations: maximum_consumed,
         invocation_timeout_ms: invocation_timeout_ms,
         maximum_result_bytes: maximum_result_bytes,
         usage: usage,
         readiness_resource:
           readiness_resource(participant_id, activation_id, {options, invocation_supervisor})
       }}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  defp call_with_reconciliation(registry, submission, admission_deadline) do
    GenServer.call(registry, {:submit, submission, admission_deadline}, @call_timeout)
  catch
    :exit, _reason -> safe_reconcile(registry, submission)
  end

  defp admission_open?(deadline) do
    System.monotonic_time(:millisecond) < deadline
  end

  defp safe_reconcile(registry, submission) do
    GenServer.call(registry, {:submission_outcome, submission}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  defp safe_call(registry, message) do
    safe_call(registry, message, @call_timeout)
  end

  defp safe_call(registry, message, timeout) do
    GenServer.call(registry, message, timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  defp notify_completion(state, invocation_id) do
    send(state.completion_target, {:vxpipe_tool_completion_available, self(), invocation_id})
  end

  defp readiness_resource(nil, _activation_id, _configuration), do: nil

  defp readiness_resource(participant_id, activation_id, configuration) do
    Resource.new(:tool_invocations, {:participant, participant_id}, __MODULE__, configuration,
      binding: activation_id
    )
  end

  defp usage_target(options, fallback) do
    case Keyword.get(options, :usage_target, fallback) do
      nil -> {:ok, nil}
      target -> server_pid(target)
    end
  end

  defp server_pid(server) do
    case GenServer.whereis(server) do
      pid when is_pid(pid) -> {:ok, pid}
      _missing -> {:error, :unavailable}
    end
  rescue
    _exception -> {:error, :unavailable}
  end
end
