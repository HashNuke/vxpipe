defmodule Vxpipe.CallEngine.Archive.Subscriber do
  @moduledoc false

  use GenServer

  @behaviour Vxpipe.CallEngine.Readiness.Adapter

  alias Vxpipe.CallEngine.Readiness.Resource

  alias Vxpipe.CallEngine.Archive.{CompletionFact, Fact, Handoff, Subscriber.State}

  def start_link(options), do: GenServer.start_link(__MODULE__, options)

  def child_spec(options) do
    %{
      id: {__MODULE__, make_ref()},
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary,
      shutdown: 5_000
    }
  end

  @spec handoff(pid()) :: Handoff.t()
  def handoff(subscriber), do: GenServer.call(subscriber, :handoff)

  @doc false
  def delivery_options(subscriber), do: GenServer.call(subscriber, :delivery_options, 250)

  @impl Vxpipe.CallEngine.Readiness.Adapter
  def readiness(subscriber) do
    GenServer.call(subscriber, :readiness, 1_000)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @impl true
  def init(options) do
    with {:ok, writer} <- writer(options),
         {:ok, capacity} <- positive_integer(options, :maximum_pending_facts),
         {:ok, retry_delay_ms} <- non_negative_integer(options, :retry_delay_ms),
         {:ok, drain_timeout_ms} <- positive_integer(options, :drain_timeout_ms),
         {:ok, now} <- now(options) do
      handoff = Handoff.new(self(), capacity)
      maximum_attempts = Keyword.get(options, :maximum_attempts, :infinity)
      if maximum_attempts != :infinity, do: Process.flag(:trap_exit, true)

      {:ok,
       %State{
         handoff: handoff,
         readiness_resource: Resource.new(:archive, :room, __MODULE__, options),
         writer: writer,
         retry_delay_ms: retry_delay_ms,
         drain_timeout_ms: drain_timeout_ms,
         pending: :queue.new(),
         current: nil,
         writer_task: nil,
         source_monitor: if(options[:source], do: Process.monitor(options[:source])),
         maximum_attempts: maximum_attempts,
         attempt_timeout_ms: Keyword.get(options, :attempt_timeout_ms, :infinity),
         closing?: false,
         drain_timer: nil,
         archive_context: nil,
         source_reason: nil,
         source_stopped_at: nil,
         now: now,
         completion_enqueued?: false,
         completion_finished?: false
       }}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call(:readiness, _from, state) do
    status =
      cond do
        state.closing? or not Handoff.stats(state.handoff).open? -> :failed
        state.source_monitor == nil -> :preparing
        true -> :ready
      end

    {:reply, {:ok, state.readiness_resource, status}, state}
  end

  def handle_call(:handoff, _from, state), do: {:reply, state.handoff, state}

  def handle_call(:delivery_options, _from, state) do
    options = [
      writer: state.writer,
      maximum_pending_facts: state.handoff.capacity,
      retry_delay_ms: state.retry_delay_ms,
      drain_timeout_ms: state.drain_timeout_ms
    ]

    {:reply, {:ok, options}, state}
  end

  @impl true
  def handle_info({:vxpipe_archive, kind, token, value}, state) do
    case Handoff.message(state.handoff, {kind, token, value}) do
      {:ok, {:fact, fact}} -> state |> enqueue(fact) |> continue()
      {:ok, {:source_started, source}} -> {:noreply, monitor_source(state, source)}
      {:ok, {:source_stopped, reason}} -> state |> begin_drain(reason) |> continue()
      :error -> {:noreply, state}
    end
  end

  def handle_info(:write_current, %State{current: nil} = state), do: continue(state)

  def handle_info(:write_current, %State{writer_task: nil} = state) do
    {_origin, value} = state.current

    writer = state.writer
    supervisor = Vxpipe.CallEngine.ArchiveWriterTaskSupervisor
    write = fn -> safe_write(writer, value) end

    # A finite attempt's deadline is owned here. Link it so a queue crash
    # cannot leave a blocked writer behind without its deadline.
    task =
      if state.maximum_attempts == :infinity,
        do: Task.Supervisor.async_nolink(supervisor, write),
        else: Task.Supervisor.async(supervisor, write)

    timer =
      if state.attempt_timeout_ms != :infinity,
        do: Process.send_after(self(), {:write_timeout, task.ref}, state.attempt_timeout_ms)

    {:noreply, %{state | writer_task: task, attempts: state.attempts + 1, attempt_timer: timer}}
  end

  def handle_info({:write_timeout, reference}, %State{writer_task: %Task{ref: reference}} = state) do
    Task.shutdown(state.writer_task, :brutal_kill)
    state |> clear_task() |> retry() |> continue()
  end

  def handle_info(:retry_current, %State{current: nil} = state), do: continue(state)

  def handle_info(:retry_current, %State{writer_task: nil} = state) do
    send(self(), :write_current)
    {:noreply, state}
  end

  def handle_info({reference, outcome}, %State{writer_task: %Task{ref: reference}} = state) do
    Process.demonitor(reference, [:flush])
    state = clear_task(state)

    case outcome do
      :ok -> state |> accepted() |> continue()
      {:discard, _reason} -> state |> discarded() |> continue()
      {:retry, _reason} -> state |> retry() |> continue()
    end
  end

  def handle_info(
        {:DOWN, reference, :process, _pid, reason},
        %State{source_monitor: reference} = state
      ) do
    state |> begin_drain(reason) |> continue()
  end

  def handle_info(
        {:DOWN, reference, :process, _pid, reason},
        %State{writer_task: %Task{ref: reference}} = state
      ) do
    state
    |> clear_task()
    |> retry({:writer_exit, reason})
    |> continue()
  end

  def handle_info(:drain_timeout, state) do
    terminate_writer(state.writer_task)
    _abandoned = Handoff.abandon_pending(state.handoff)
    {:stop, :normal, %{state | writer_task: nil, current: nil, pending: :queue.new()}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp enqueue(state, fact) do
    state = state |> capture_archive_context(fact) |> enqueue_entry({:handoff, fact})
    start_next(state)
  end

  defp enqueue_entry(state, entry) do
    %{state | pending: :queue.in(entry, state.pending)}
  end

  defp enqueue_completion(state, fact) do
    state
    |> Map.put(:completion_enqueued?, true)
    |> enqueue_entry({:completion, fact})
    |> start_next()
  end

  defp capture_archive_context(state, %Fact{} = fact) do
    context = %{
      tenant_id: fact.tenant_id,
      call_id: fact.call_id,
      room_id: fact.room_id,
      incarnation_id: fact.incarnation_id,
      source_policy: fact.source_policy,
      maximum_sequence: fact.sequence
    }

    case state.archive_context do
      nil ->
        %{state | archive_context: context}

      %{tenant_id: tenant_id, call_id: call_id, incarnation_id: incarnation_id} = existing
      when tenant_id == fact.tenant_id and call_id == fact.call_id and
             incarnation_id == fact.incarnation_id ->
        maximum_sequence = max(existing.maximum_sequence, fact.sequence)
        %{state | archive_context: %{existing | maximum_sequence: maximum_sequence}}

      _conflicting_context ->
        state
    end
  end

  defp capture_archive_context(state, _fact), do: state

  defp start_next(%State{current: nil, writer_task: nil} = state) do
    case :queue.out(state.pending) do
      {{:value, entry}, pending} ->
        send(self(), :write_current)
        %{state | current: entry, pending: pending, attempts: 0}

      {:empty, _pending} ->
        state
    end
  end

  defp start_next(state), do: state

  defp accepted(%State{current: {:handoff, _fact}} = state) do
    :ok = Handoff.acknowledge(state.handoff)
    state |> Map.put(:current, nil) |> start_next()
  end

  defp accepted(%State{current: {:completion, _fact}} = state) do
    state
    |> Map.put(:current, nil)
    |> Map.put(:completion_finished?, true)
    |> start_next()
  end

  defp discarded(%State{current: {:handoff, _fact}} = state) do
    :ok = Handoff.discard(state.handoff)
    state |> Map.put(:current, nil) |> start_next()
  end

  defp discarded(%State{current: {:completion, _fact}} = state) do
    state
    |> Map.put(:current, nil)
    |> Map.put(:completion_finished?, true)
    |> start_next()
  end

  defp clear_task(state) do
    cancel_timer(state.attempt_timer)
    %{state | writer_task: nil, attempt_timer: nil}
  end

  defp retry(state), do: retry(state, :writer_retry)

  defp retry(state, _reason) do
    if retry?(state.attempts, state.maximum_attempts) do
      :ok = Handoff.retry(state.handoff)
      Process.send_after(self(), :retry_current, state.retry_delay_ms)
      state
    else
      discarded(state)
    end
  end

  @doc false
  def retry?(_attempts, :infinity), do: true
  def retry?(attempts, limit), do: attempts < limit

  defp begin_drain(%State{closing?: true} = state, _reason), do: state

  defp begin_drain(state, reason) do
    Handoff.close(state.handoff)
    demonitor_source(state.source_monitor)
    timer = Process.send_after(self(), :drain_timeout, state.drain_timeout_ms)
    source_stopped_at = state.now.()

    %{
      state
      | closing?: true,
        source_monitor: nil,
        drain_timer: timer,
        source_reason: reason,
        source_stopped_at: source_stopped_at
    }
  end

  defp monitor_source(%State{source_monitor: nil, closing?: false} = state, source) do
    %{state | source_monitor: Process.monitor(source)}
  end

  defp monitor_source(state, _source), do: state

  defp continue(state) do
    state = maybe_enqueue_completion(state)

    if drained?(state) do
      cancel_timer(state.drain_timer)
      {:stop, :normal, state}
    else
      {:noreply, state}
    end
  end

  defp drained?(state) do
    state.closing? and is_nil(state.current) and is_nil(state.writer_task) and
      :queue.is_empty(state.pending) and Handoff.stats(state.handoff).pending == 0 and
      (is_nil(state.archive_context) or state.completion_finished?)
  end

  defp maybe_enqueue_completion(%State{archive_context: nil} = state), do: state
  defp maybe_enqueue_completion(%State{closing?: false} = state), do: state
  defp maybe_enqueue_completion(%State{completion_enqueued?: true} = state), do: state

  defp maybe_enqueue_completion(state) do
    if is_nil(state.current) and is_nil(state.writer_task) and :queue.is_empty(state.pending) and
         Handoff.stats(state.handoff).pending == 0 do
      enqueue_completion(state, completion_fact(state))
    else
      state
    end
  end

  defp completion_fact(state) do
    CompletionFact.build(
      state.archive_context,
      Handoff.stats(state.handoff),
      Handoff.source_reason(state.handoff, state.source_reason),
      state.source_stopped_at
    )
  end

  defp safe_write({module, context}, fact) do
    case apply(module, :write, [context, fact]) do
      :ok -> :ok
      {:retry, _reason} = retry -> retry
      {:discard, _reason} = discard -> discard
      _invalid -> {:discard, :invalid_writer_outcome}
    end
  rescue
    _error -> {:retry, :writer_exception}
  catch
    :exit, _reason -> {:retry, :writer_exit}
    _kind, _reason -> {:retry, :writer_failure}
  end

  defp writer(options) do
    case Keyword.get(options, :writer) do
      {module, context} when is_atom(module) -> {:ok, {module, context}}
      _invalid -> {:error, :invalid_archive_writer}
    end
  end

  defp positive_integer(options, key) do
    case Keyword.get(options, key) do
      value when is_integer(value) and value > 0 -> {:ok, value}
      _invalid -> {:error, {:invalid_archive_option, key}}
    end
  end

  defp non_negative_integer(options, key) do
    case Keyword.get(options, key) do
      value when is_integer(value) and value >= 0 -> {:ok, value}
      _invalid -> {:error, {:invalid_archive_option, key}}
    end
  end

  defp now(options) do
    case Keyword.get(options, :now, fn -> DateTime.utc_now() end) do
      now when is_function(now, 0) -> {:ok, now}
      _invalid -> {:error, {:invalid_archive_option, :now}}
    end
  end

  defp terminate_writer(nil), do: :ok

  defp terminate_writer(%Task{pid: pid}) do
    _result =
      Task.Supervisor.terminate_child(Vxpipe.CallEngine.ArchiveWriterTaskSupervisor, pid)

    :ok
  end

  defp demonitor_source(nil), do: :ok
  defp demonitor_source(reference), do: Process.demonitor(reference, [:flush])

  defp cancel_timer(nil), do: :ok

  defp cancel_timer(reference) do
    _result = Process.cancel_timer(reference)
    :ok
  end
end
