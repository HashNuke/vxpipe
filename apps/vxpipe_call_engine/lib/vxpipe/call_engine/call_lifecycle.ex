defmodule Vxpipe.CallEngine.CallLifecycle do
  @moduledoc false

  use GenServer

  alias Vxpipe.CallEngine.CallLifecycle.ProcessTimer
  alias Vxpipe.CallEngine.{ResolvedCallPlan, Telemetry}
  alias Vxpipe.CallEngine.Readiness.Blockers

  @call_timeout 1_000

  def start_link(options) do
    incarnation_id = Keyword.fetch!(options, :incarnation_id)
    GenServer.start_link(__MODULE__, options, name: via(incarnation_id))
  end

  def child_spec(options) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary,
      significant: true
    }
  end

  @spec bind(String.t(), pid()) :: {:ok, pid()} | {:error, :unavailable}
  def bind(incarnation_id, authority) when is_binary(incarnation_id) and is_pid(authority) do
    lifecycle = via(incarnation_id)

    case safe_call(lifecycle, {:bind, authority}) do
      {:ok, pid} when is_pid(pid) -> {:ok, pid}
      _unavailable -> {:error, :unavailable}
    end
  end

  def allow_entry_wait(lifecycle, wait_ms), do: safe_call(lifecycle, {:allow_entry_wait, wait_ms})

  def readiness_deadline(lifecycle), do: safe_call(lifecycle, :readiness_deadline)

  def startup_progress(nil, _source, _blockers), do: :ok

  def startup_progress(incarnation, source, blockers)
      when is_binary(incarnation) and is_list(blockers),
      do: safe_call(via(incarnation), {:startup_progress, source, Blockers.kinds(blockers)})

  def startup_progress(lifecycle, source, blockers) when is_pid(lifecycle) and is_list(blockers),
    do: safe_call(lifecycle, {:startup_progress, source, Blockers.kinds(blockers)})

  @spec ready(pid()) :: :ok | {:error, :unavailable}
  def ready(lifecycle) when is_pid(lifecycle) do
    case safe_call(lifecycle, :ready) do
      :ok -> :ok
      _unavailable -> {:error, :unavailable}
    end
  end

  @spec waiting(pid()) :: :ok | {:error, :unavailable}
  def waiting(lifecycle) when is_pid(lifecycle) do
    case safe_call(lifecycle, :waiting) do
      :ok -> :ok
      _unavailable -> {:error, :unavailable}
    end
  end

  @spec activity(pid()) :: :ok | {:error, :unavailable}
  def activity(lifecycle) when is_pid(lifecycle) do
    case safe_call(lifecycle, :activity) do
      :ok -> :ok
      _unavailable -> {:error, :unavailable}
    end
  end

  @spec suspend(pid()) :: :ok | {:error, :unavailable}
  def suspend(lifecycle) when is_pid(lifecycle) do
    case safe_call(lifecycle, :suspend) do
      :ok -> :ok
      _unavailable -> {:error, :unavailable}
    end
  end

  @spec claim_idle(pid(), reference()) :: :ok | {:error, :stale | :unavailable}
  def claim_idle(lifecycle, token) when is_pid(lifecycle) and is_reference(token) do
    case safe_call(lifecycle, {:claim_idle, token}) do
      :ok -> :ok
      {:error, :stale} -> {:error, :stale}
      _unavailable -> {:error, :unavailable}
    end
  end

  @spec dismiss_idle(pid(), reference()) :: :ok | {:error, :stale | :unavailable}
  def dismiss_idle(lifecycle, token) when is_pid(lifecycle) and is_reference(token) do
    case safe_call(lifecycle, {:dismiss_idle, token}) do
      :ok -> :ok
      {:error, :stale} -> {:error, :stale}
      _unavailable -> {:error, :unavailable}
    end
  end

  @spec startup_failed(String.t(), atom()) ::
          :ok | {:ignored, :expired | :failed | :ready} | {:error, :unavailable}
  def startup_failed(incarnation_id, reason)
      when is_binary(incarnation_id) and is_atom(reason) do
    case safe_call(via(incarnation_id), {:startup_failed, reason}) do
      :ok -> :ok
      {:ignored, status} when status in [:expired, :failed, :ready] -> {:ignored, status}
      _unavailable -> {:error, :unavailable}
    end
  end

  @impl true
  def init(options) do
    with %ResolvedCallPlan{} = plan <- Keyword.get(options, :plan),
         settings when is_list(settings) <- Keyword.get(options, :call_lifecycle),
         readiness_timeout_ms
         when is_integer(readiness_timeout_ms) and
                readiness_timeout_ms > 0 <-
           Keyword.get(settings, :readiness_timeout_ms),
         idle_timeout_ms when is_integer(idle_timeout_ms) and idle_timeout_ms > 0 <-
           Keyword.get(settings, :idle_timeout_ms),
         {timer_module, timer_options} <- Keyword.get(settings, :timer, {ProcessTimer, []}),
         true <- timer?(timer_module, timer_options) do
      readiness_timeout_ms =
        if plan.direction == :outgoing,
          do: readiness_timeout_ms + plan.ring_timeout_ms,
          else: readiness_timeout_ms

      state = %{
        authority: nil,
        idle: :inactive,
        idle_timeout_ms: idle_timeout_ms,
        readiness: :pending,
        startup_started_at: Telemetry.started_at(),
        startup_sources: %{},
        startup_blockers: [],
        readiness_deadline_ms: System.monotonic_time(:millisecond) + readiness_timeout_ms,
        timer: {timer_module, timer_options},
        timers: %{},
        unbound_events: []
      }

      state = schedule(state, :max_duration, plan.max_duration_ms)
      {:ok, schedule(state, :readiness, readiness_timeout_ms)}
    else
      _invalid -> {:stop, :invalid_configuration}
    end
  end

  @impl true
  def handle_call({:bind, authority}, _from, %{authority: nil} = state) do
    Enum.each(Enum.reverse(state.unbound_events), &notify(authority, &1))
    {:reply, {:ok, self()}, %{state | authority: authority, unbound_events: []}}
  end

  def handle_call({:bind, authority}, _from, %{authority: authority} = state) do
    {:reply, {:ok, self()}, state}
  end

  def handle_call({:bind, _authority}, _from, state) do
    {:reply, {:error, :already_bound}, state}
  end

  # Preserve the remaining startup budget across the configured menu or phone wait.
  def handle_call({:allow_entry_wait, wait_ms}, _from, %{readiness: :pending} = state) do
    deadline = state.readiness_deadline_ms + wait_ms
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)
    state = state |> cancel(:readiness) |> schedule(:readiness, remaining)
    {:reply, {:ok, deadline}, %{state | readiness_deadline_ms: deadline}}
  end

  def handle_call({:allow_entry_wait, _wait}, _from, state),
    do: {:reply, {:error, :unavailable}, state}

  def handle_call(:readiness_deadline, _from, state),
    do: {:reply, state.readiness_deadline_ms, state}

  def handle_call({:startup_progress, source, blockers}, _from, %{readiness: :pending} = state) do
    sources =
      if blockers == [],
        do: Map.delete(state.startup_sources, source),
        else: Map.put(state.startup_sources, source, blockers)

    current = sources |> Map.values() |> List.flatten() |> Enum.uniq() |> Enum.sort()

    if current != state.startup_blockers,
      do: Telemetry.startup_progress(state.startup_started_at, current)

    {:reply, :ok, %{state | startup_sources: sources, startup_blockers: current}}
  end

  def handle_call({:startup_progress, _source, _blockers}, _from, state), do: {:reply, :ok, state}

  def handle_call(:ready, _from, %{readiness: :pending} = state) do
    startup_stop(state, :ready)
    {:reply, :ok, state |> cancel(:readiness) |> Map.put(:readiness, :ready)}
  end

  def handle_call(:ready, _from, %{readiness: :ready} = state), do: {:reply, :ok, state}
  def handle_call(:ready, _from, state), do: {:reply, {:error, :unavailable}, state}

  def handle_call(:waiting, _from, %{readiness: :ready, idle: :inactive} = state) do
    state = state |> schedule(:idle, state.idle_timeout_ms) |> Map.put(:idle, :armed)
    {:reply, :ok, state}
  end

  def handle_call(:waiting, _from, state), do: {:reply, :ok, state}

  def handle_call(:activity, _from, state) do
    {:reply, :ok, state |> cancel(:idle) |> Map.put(:idle, :inactive)}
  end

  def handle_call(:suspend, _from, %{idle: :armed} = state) do
    {:reply, :ok, state |> cancel(:idle) |> Map.put(:idle, :inactive)}
  end

  def handle_call(:suspend, _from, state), do: {:reply, :ok, state}

  def handle_call({:claim_idle, token}, _from, %{idle: {:notified, token}} = state) do
    {:reply, :ok, %{state | idle: {:delivered, token}}}
  end

  def handle_call({:claim_idle, _token}, _from, state) do
    {:reply, {:error, :stale}, state}
  end

  def handle_call({:dismiss_idle, token}, _from, %{idle: {phase, token}} = state)
      when phase in [:notified, :delivered] do
    {:reply, :ok, %{state | idle: :inactive}}
  end

  def handle_call({:dismiss_idle, _token}, _from, state) do
    {:reply, {:error, :stale}, state}
  end

  def handle_call({:startup_failed, reason}, _from, %{readiness: :pending} = state) do
    startup_stop(state, if(reason == :caller_disconnected, do: :disconnected, else: :failed))

    state =
      state
      |> cancel(:readiness)
      |> Map.put(:readiness, :failed)
      |> deliver({:startup_failure, reason})

    {:reply, :ok, state}
  end

  def handle_call({:startup_failed, _reason}, _from, state) do
    {:reply, {:ignored, state.readiness}, state}
  end

  @impl true
  def handle_info({:vxpipe_call_lifecycle_timer, token, event}, state) do
    case Map.get(state.timers, event) do
      %{token: ^token} -> {:noreply, fire(event, token, state)}
      _missing_or_stale -> {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    Enum.each(state.timers, fn {_event, timer} -> cancel_timer(timer, state.timer) end)
    :ok
  end

  defp startup_stop(%{readiness: :pending} = state, outcome) do
    blockers = if outcome == :ready, do: [], else: state.startup_blockers
    Telemetry.startup_stop(state.startup_started_at, outcome, blockers)
  end

  defp startup_stop(_state, _outcome), do: :ok

  defp schedule(state, event, timeout_ms) do
    token = make_ref()
    {timer_module, timer_options} = state.timer
    handle = timer_module.schedule(self(), token, event, timeout_ms, timer_options)
    timer = %{handle: handle, token: token}
    %{state | timers: Map.put(state.timers, event, timer)}
  end

  defp cancel(state, event) do
    case Map.pop(state.timers, event) do
      {nil, _timers} ->
        state

      {timer, timers} ->
        cancel_timer(timer, state.timer)
        %{state | timers: timers}
    end
  end

  defp cancel_timer(timer, {timer_module, timer_options}) do
    timer_module.cancel(timer.handle, timer_options)
  end

  defp fire(:readiness, _token, state) do
    startup_stop(state, :timeout)

    state
    |> Map.put(:readiness, :expired)
    |> remove_timer(:readiness)
    |> deliver(:readiness)
  end

  defp fire(:idle, token, state) do
    state
    |> Map.put(:idle, {:notified, token})
    |> remove_timer(:idle)
    |> deliver({:idle, token})
  end

  defp fire(:max_duration, _token, state) do
    startup_stop(state, :timeout)

    state
    |> cancel(:readiness)
    |> Map.put(:readiness, :expired)
    |> remove_timer(:max_duration)
    |> deliver(:max_duration)
  end

  defp fire(event, _token, state), do: state |> remove_timer(event) |> deliver(event)

  defp deliver(state, event) do
    if is_pid(state.authority) do
      notify(state.authority, event)
      state
    else
      %{state | unbound_events: [event | state.unbound_events]}
    end
  end

  defp remove_timer(state, event), do: %{state | timers: Map.delete(state.timers, event)}

  defp notify(authority, event), do: send(authority, {:vxpipe_call_lifecycle, self(), event})

  defp timer?(timer_module, timer_options) do
    is_atom(timer_module) and is_list(timer_options) and Code.ensure_loaded?(timer_module) and
      function_exported?(timer_module, :schedule, 5) and
      function_exported?(timer_module, :cancel, 2)
  end

  defp safe_call(server, request) do
    GenServer.call(server, request, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  defp via(incarnation_id) do
    Vxpipe.CallEngine.ProcessNames.name({:call_lifecycle, incarnation_id})
  end
end
