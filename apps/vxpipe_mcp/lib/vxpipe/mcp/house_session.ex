defmodule Vxpipe.MCP.HouseSession do
  @moduledoc false
  use GenServer

  alias Vxpipe.MCP.HouseGetWorker

  @generation 1
  @closing 2

  def start_link(opts) do
    {name_opts, init_opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, init_opts, name_opts)
  end

  @doc false
  def reconnect(client, generation, kind, deadline)
      when is_integer(generation) and is_integer(deadline) do
    remaining = deadline - now()

    if remaining > 0 do
      GenServer.call(client, {:reconnect, generation, kind, deadline}, remaining)
    else
      GenServer.cast(client, {:expire, generation})
      {:error, :timeout}
    end
  catch
    :exit, _reason -> {:error, :timeout}
  end

  @impl true
  def init(opts) do
    transport_supervisor = Keyword.get(opts, :transport_supervisor)

    case precheck_transport(opts, transport_supervisor) do
      :ok ->
        state = %{
          base: nil,
          transport_supervisor: transport_supervisor,
          admission: Keyword.get(opts, :submission_admission),
          get_worker: nil,
          get_monitor: nil,
          closed: false,
          use_sse?: Keyword.get(opts, :use_sse, true),
          reconnect_enabled: Keyword.get(opts, :reconnect, false),
          connection_options: opts,
          integration: Keyword.get(opts, :vxpipe_integration),
          generation: 0,
          generation_counter: :atomics.new(2, []),
          live: false,
          last_reconnect_at: nil
        }

        if Keyword.get(opts, :defer_connection, false) do
          {:ok, state, {:continue, {:connect, opts}}}
        else
          connect(opts, state)
        end

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_continue({:connect, opts}, state) do
    case connect(opts, state) do
      {:ok, connected} -> {:noreply, connected}
      {:stop, reason} -> {:stop, reason, state}
    end
  end

  defp connect(_opts, state) do
    case open_wire_session(state) do
      {:ok, client} -> {:ok, maybe_start_get(%{state | base: client, live: true})}
      {:error, _} -> {:stop, :connection_failed}
    end
  end

  defp open_wire_session(state) do
    base_opts = Map.get(state, :connection_options, [])
    opts = Keyword.put(base_opts, :submission_admission, generation_gate(state))

    with {:ok, initialized_opts} <- initialize_headers(opts),
         {:ok, %{endpoint: endpoint, connect: connect_opts}} <-
           Vxpipe.MCP.HouseOptions.build(initialized_opts) do
      McpHouse.Client.connect(endpoint, with_cacerts(connect_opts, initialized_opts))
      |> Vxpipe.MCP.RetryDiagnostics.report(endpoint, :initialize)
    end
  end

  # Single generation gate for all wire attempts. Server IDs can repeat, so
  # the local generation (counter) decides. Old checkouts keep their captured
  # gate and fail closed as :session_retired without a new POST.
  defp generation_gate(%{
         generation_counter: counter,
         generation: generation,
         admission: original
       }) do
    fn method, stage, permission ->
      if :atomics.get(counter, @generation) == generation and
           (method == :delete or :atomics.get(counter, @closing) == 0) do
        case original do
          nil -> :ok
          admit when is_function(admit, 3) -> admit.(method, stage, permission)
          _ -> {:error, :session_retired}
        end
      else
        {:error, :session_retired}
      end
    end
  end

  # Trusted local CA for loopback HTTPS fixtures. HouseOptions owns the public
  # address policy and resolver; this only adds the caller-supplied DER bundle.
  defp with_cacerts(connect_opts, opts) do
    case Keyword.fetch(opts, :cacerts) do
      {:ok, certs} when is_list(certs) and certs != [] ->
        policy = Keyword.get(connect_opts, :network_policy, [])
        policy = Keyword.put(policy, :cacerts, certs)
        Keyword.put(connect_opts, :network_policy, policy)

      _ ->
        connect_opts
    end
  end

  defp initialize_headers(opts) do
    case Keyword.get(opts, :auth_provider) do
      {Vxpipe.MCP.OAuthSessionHeaders = provider, %Vxpipe.MCP.RuntimeAuthProvider{} = descriptor} ->
        with {:ok, snapshot} <- provider.init(descriptor),
             do: {:ok, Keyword.put(opts, :auth_provider, {provider, snapshot})}

      _ ->
        {:ok, opts}
    end
  catch
    :exit, :mcp_credentials_unavailable -> {:error, :connection_failed}
  end

  @impl true
  def handle_call(:house_status, _from, %{base: nil} = state) do
    {:reply, {:error, :connection_failed}, state}
  end

  def handle_call(:house_status, _from, %{closed: true} = state) do
    {:reply, {:error, :connection_failed}, state}
  end

  def handle_call(:house_status, _from, %{live: false} = state) do
    {:reply, {:error, :connection_failed}, state}
  end

  def handle_call(:house_status, _from, %{base: base} = state) do
    {:reply,
     {:ok,
      %{
        connection_status: :ready,
        protocol_version: base.protocol_version,
        server_info: base.server_info,
        capabilities: base.capabilities
      }}, state}
  end

  def handle_call(:get_session, _from, %{base: nil} = state) do
    {:reply, {:error, :connection_failed}, state}
  end

  def handle_call(:get_session, _from, %{closed: true} = state) do
    {:reply, {:error, :connection_failed}, state}
  end

  def handle_call(:get_session, _from, %{live: false, generation: generation} = state) do
    {:reply, {:error, {:session_expired, generation}}, state}
  end

  def handle_call(:get_session, _from, %{base: base, integration: integration} = state) do
    {:reply, {:ok, %{base: base, integration: integration, generation: state.generation}}, state}
  end

  def handle_call(:disconnect, _from, %{base: nil} = state) do
    {:reply, :ok, invalidate_for_close(state)}
  end

  def handle_call(:disconnect, _from, state) do
    deadline = now() + 250
    {result, state} = retire_transports(state, deadline)
    remaining = deadline - now()

    if result == :ok and remaining > 0 do
      McpHouse.Client.close(state.base, timeout: remaining)
    end

    {:reply, :ok, state}
  end

  def handle_call({:house_close_prepare, _permission, _deadline}, _from, %{closed: true} = state),
    do: {:reply, :already_closed, state}

  def handle_call({:house_close_prepare, _permission, _deadline}, _from, %{base: nil} = state),
    do: {:reply, {:error, :connection_failed}, state}

  def handle_call({:house_close_prepare, permission, deadline}, _from, state) do
    case check_cleanup_permission(state, permission) do
      :ok ->
        {result, retired} = retire_transports(state, deadline)
        reply = if result == :ok, do: {:ok, retired.base}, else: {:error, :session_retired}
        {:reply, reply, retired}

      error ->
        {:reply, error, state}
    end
  end

  def handle_call({:reconnect, generation, kind, deadline}, _from, state)
      when is_integer(generation) do
    cond do
      Map.get(state, :closed) == true ->
        {:reply, {:error, :closed}, state}

      generation != Map.get(state, :generation, 0) ->
        {:reply, {:error, :stale}, state}

      true ->
        marked = mark_generation_expired(state, generation)
        {:reply, result, next} = attempt_recovery(marked, kind, deadline)
        {:reply, result, next}
    end
  end

  @impl true
  def handle_cast({:expire, generation}, %{generation: generation, closed: false} = state) do
    {:noreply, mark_generation_expired(state, generation)}
  end

  def handle_cast({:expire, _generation}, state), do: {:noreply, state}

  @impl true
  def handle_info({:DOWN, ref, :process, pid, reason}, %{get_monitor: ref} = state)
      when is_pid(pid) do
    state = %{state | get_worker: nil, get_monitor: nil}

    case reason do
      {:shutdown, :session_expired} when not state.closed ->
        marked = mark_generation_expired(state, state.generation)
        {:reply, _result, next} = attempt_recovery(marked, :get, now() + 5_000)
        {:noreply, next}

      :normal ->
        {:noreply, state}

      _ ->
        :ok = stop_operation_workers(state)
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, _ref, :process, _pid, _reason}, state), do: {:noreply, state}

  @impl true
  def format_status(status), do: Map.new(status, fn {key, _value} -> {key, :redacted} end)

  defp check_cleanup_permission(%{admission: nil}, _permission), do: :ok

  defp check_cleanup_permission(%{admission: admission}, permission) do
    try do
      case admission.(:delete, :prepare, permission) do
        :ok -> :ok
        _ -> {:error, :session_retired}
      end
    rescue
      _ -> {:error, :session_retired}
    catch
      _, _ -> {:error, :session_retired}
    end
  end

  defp retire_transports(state, deadline) do
    {result, state} = retire_get_worker(state, deadline)
    :ok = stop_operation_workers(state)
    {result, invalidate_for_close(state)}
  end

  # Fences every checkout: old gates fail closed as :session_retired without a
  # new POST, and no future checkout succeeds because the session is closed.
  defp invalidate_for_close(state) do
    # Retain this generation's cleanup authority for its final DELETE while
    # rejecting every ordinary request using a previously obtained checkout.
    :atomics.put(state.generation_counter, @closing, 1)
    %{state | closed: true, live: false}
  end

  # Retire the standalone GET receiver before DELETE. The worker's watcher is
  # the sole awaiter of the public stream operation; this path performs one
  # bounded cancel and then waits for the worker's natural (:normal) stop,
  # which follows the watcher's await terminal. Only then is DELETE safe.
  defp retire_get_worker(%{get_worker: nil} = state, _deadline) do
    if Map.get(state, :get_monitor), do: Process.demonitor(state.get_monitor, [:flush])
    {:ok, %{state | get_worker: nil, get_monitor: nil}}
  end

  defp retire_get_worker(%{get_worker: worker, get_monitor: ref} = state, deadline) do
    with :ok <- cancel_get_worker(worker, deadline),
         :ok <- await_get_retirement(worker, ref, deadline) do
      {:ok, %{state | get_worker: nil, get_monitor: nil}}
    else
      _ -> {:error, state}
    end
  end

  defp cancel_get_worker(worker, deadline) do
    case GenServer.call(worker, :get_operation, max(deadline - now(), 0)) do
      {:ok, operation} -> cancel_stream_once(operation, deadline)
    end
  catch
    # The existing monitor still carries the actual reason for a stream that
    # finished before the call reached its worker.
    :exit, {:noproc, _} -> :ok
    :exit, {:normal, _} -> :ok
    :exit, _ -> {:error, :session_retired}
  end

  defp cancel_stream_once(operation, deadline) do
    remaining = max(deadline - now(), 0)

    if remaining <= 0 do
      {:error, :session_retired}
    else
      task =
        Task.async(fn ->
          try do
            _ = McpHouse.Client.cancel(operation)
            :ok
          catch
            :exit, _ -> :ok
            _, _ -> :ok
          end
        end)

      case Task.yield(task, remaining) || Task.shutdown(task, :brutal_kill) do
        {:ok, _} -> :ok
        _ -> {:error, :session_retired}
      end
    end
  end

  defp await_get_retirement(worker, ref, deadline) do
    receive do
      {:DOWN, ^ref, :process, ^worker, reason}
      when reason in [:normal, {:shutdown, :session_expired}] ->
        :ok

      {:DOWN, ^ref, :process, ^worker, _reason} ->
        {:error, :session_retired}
    after
      max(deadline - now(), 0) -> {:error, :session_retired}
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp precheck_transport(_opts, nil), do: :ok

  defp precheck_transport(_opts, supervisor) when is_pid(supervisor) do
    if Process.alive?(supervisor), do: :ok, else: {:error, :connection_failed}
  end

  defp precheck_transport(_opts, {:via, _, _} = via) do
    case GenServer.whereis(via) do
      pid when is_pid(pid) ->
        if Process.alive?(pid), do: :ok, else: {:error, :connection_failed}

      _ ->
        {:error, :connection_failed}
    end
  catch
    _, _ -> {:error, :connection_failed}
  end

  defp precheck_transport(_opts, _invalid), do: {:error, :connection_failed}

  defp maybe_start_get(%{use_sse?: false} = state), do: state

  defp maybe_start_get(%{base: base} = state) do
    supervisor = resolve_transport(state)

    if is_pid(supervisor) and Process.alive?(supervisor) do
      child =
        Supervisor.child_spec(
          {HouseGetWorker, [base: base]},
          restart: :temporary,
          shutdown: 5_000
        )

      case DynamicSupervisor.start_child(supervisor, child) do
        {:ok, pid} ->
          ref = Process.monitor(pid)
          GenServer.cast(pid, :listen)
          %{state | get_worker: pid, get_monitor: ref}

        {:error, _reason} ->
          state
      end
    else
      state
    end
  catch
    :exit, _reason -> state
  end

  defp stop_operation_workers(state) do
    supervisor = resolve_transport(state)
    get_worker = Map.get(state, :get_worker)

    try do
      if is_pid(supervisor) and Process.alive?(supervisor) do
        for {_, pid, _, _} <- DynamicSupervisor.which_children(supervisor),
            is_pid(pid) and pid != get_worker do
          try do
            ref = Process.monitor(pid)
            _ = DynamicSupervisor.terminate_child(supervisor, pid)

            receive do
              {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
            after
              1_000 ->
                Process.demonitor(ref, [:flush])
                if Process.alive?(pid), do: Process.exit(pid, :kill)
                :ok
            end
          catch
            :exit, _ -> :ok
            _, _ -> :ok
          end
        end
      end

      :ok
    catch
      :exit, _ -> :ok
      _, _ -> :ok
    end
  end

  @get_reconnect_cooldown_ms 200

  defp mark_generation_expired(state, old_generation) do
    next = old_generation + 1
    :atomics.put(state.generation_counter, @generation, next)
    :ok = stop_operation_workers(state)
    %{state | generation: next, live: false}
  end

  defp attempt_recovery(marked, kind, deadline) do
    cond do
      Map.get(marked, :reconnect_enabled) != true ->
        {:reply, {:error, :reconnect_disabled}, marked}

      deadline - now() <= 0 ->
        {:reply, {:error, :timeout}, marked}

      kind == :get and get_throttled?(marked) ->
        {:reply, {:error, :throttled}, marked}

      not is_pid(Map.get(marked, :integration)) ->
        {:reply, {:error, :no_session}, stamp_reconnect_attempt(marked)}

      true ->
        run_handshake(marked, deadline)
    end
  end

  defp get_throttled?(%{last_reconnect_at: nil}), do: false

  defp get_throttled?(%{last_reconnect_at: last}) do
    now() - last < @get_reconnect_cooldown_ms
  end

  defp stamp_reconnect_attempt(state), do: %{state | last_reconnect_at: now()}

  defp run_handshake(state, deadline) do
    case retire_get_worker(state, deadline) do
      {:ok, retired} ->
        case reconnect_before_deadline(retired, deadline) do
          {:ok, client} ->
            next =
              %{retired | base: client, live: true}
              |> stamp_reconnect_attempt()
              |> maybe_start_get()

            {:reply, {:ok, client.session_id, next.generation}, next}

          {:error, _} = error ->
            {:reply, error, stamp_reconnect_attempt(retired)}
        end

      {:error, pending} ->
        {:reply, {:error, :timeout}, stamp_reconnect_attempt(pending)}
    end
  end

  defp reconnect_before_deadline(state, deadline) do
    if deadline > now() do
      # Keep the new session's normal transport budgets. Only this handshake
      # shares the deadline of the operation that discovered the expired ID.
      # Retaining the descriptor lets each new handshake resolve its own credentials.
      task = Task.async(fn -> open_wire_session(state) end)

      case Task.yield(task, max(deadline - now(), 0)) || Task.shutdown(task, :brutal_kill) do
        {:ok, result} -> result
        _ -> {:error, :timeout}
      end
    else
      {:error, :timeout}
    end
  end

  defp resolve_transport(%{transport_supervisor: supervisor}) when is_pid(supervisor),
    do: supervisor

  defp resolve_transport(%{transport_supervisor: {:via, _, _} = via}) do
    GenServer.whereis(via)
  catch
    _, _ -> nil
  end

  defp resolve_transport(_state), do: nil
end
