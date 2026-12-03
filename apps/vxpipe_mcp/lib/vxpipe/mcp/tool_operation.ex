defmodule Vxpipe.MCP.ToolOperation do
  @moduledoc false

  alias Vxpipe.MCP.SessionLifecycle

  @spec call(
          base :: term(),
          integration :: pid(),
          client :: pid() | term(),
          tool :: String.t(),
          args :: map(),
          deadline :: integer(),
          progress_token :: integer()
        ) ::
          {:ok, map()}
          | {:error, {:not_submitted | :outcome_unknown | :remote_error, term()}}
          | {:error, term()}
  def call(base, integration, client, tool, args, deadline, progress_token) do
    watch = if is_pid(client), do: [client], else: []

    case SessionLifecycle.prepare_operation(integration, deadline, watch) do
      {:ok, operation} ->
        try do
          run_upstream(base, integration, operation, tool, args, deadline, progress_token)
        after
          SessionLifecycle.cancel_operation(integration, operation)
        end

      {:error, _reason} ->
        {:error, {:not_submitted, :admission_failed}}
    end
  catch
    :exit, reason -> {:error, {:not_submitted, reason}}
  end

  defp run_upstream(base, integration, operation, tool, args, deadline, progress_token) do
    if remaining(deadline) <= 0 do
      {:error, {:not_submitted, :timeout}}
    else
      case start_sentinel(integration, operation, deadline) do
        {:ok, sentinel, sentinel_ref} ->
          case await_claim(operation, sentinel, sentinel_ref, deadline) do
            :claimed ->
              do_upstream(
                base,
                integration,
                operation,
                sentinel,
                sentinel_ref,
                tool,
                args,
                deadline,
                progress_token
              )

            {:error, _reason} = error ->
              cleanup_sentinel(sentinel, sentinel_ref)
              error
          end

        {:error, _reason} = error ->
          error
      end
    end
  catch
    :exit, reason -> {:error, {:outcome_unknown, reason}}
  end

  # Short-lived sentinel under the integration transport supervisor. It claims
  # the prepared operation and acks before any upstream wire work starts, so
  # retirement fences the operation by killing this worker. Normal GET
  # completion leaves it alive; abrupt GET loss kills it via HouseSession.
  defp start_sentinel(integration, operation, deadline) do
    caller = self()

    child =
      Supervisor.child_spec(
        {Task, fn -> sentinel(integration, operation, caller, deadline) end},
        restart: :temporary,
        shutdown: :brutal_kill
      )

    admission = Task.async(fn -> start_child(integration, child) end)

    case Task.yield(admission, remaining(deadline)) || Task.shutdown(admission, :brutal_kill) do
      {:ok, {:ok, sentinel}} when is_pid(sentinel) ->
        {:ok, sentinel, Process.monitor(sentinel)}

      {:ok, {:error, _reason}} ->
        {:error, {:not_submitted, :admission_failed}}

      _failed ->
        {:error, {:not_submitted, :admission_failed}}
    end
  catch
    :exit, reason -> {:error, {:not_submitted, reason}}
  end

  defp start_child(integration, child) do
    case transport(integration) do
      supervisor when is_pid(supervisor) ->
        DynamicSupervisor.start_child(supervisor, child)

      _missing ->
        {:error, :no_transport}
    end
  catch
    :exit, reason -> {:error, reason}
  end

  defp sentinel(integration, operation, caller, deadline) do
    caller_ref = Process.monitor(caller)

    case SessionLifecycle.claim_operation(integration, operation, deadline) do
      :ok ->
        send(caller, {operation, :claimed})

        receive do
          {:DOWN, ^caller_ref, :process, ^caller, _reason} -> :ok
        after
          remaining(deadline) -> :ok
        end

      {:error, _reason} ->
        send(caller, {operation, :claim_failed})
        :ok
    end
  catch
    :exit, _reason ->
      try do
        send(caller, {operation, :claim_failed})
      catch
        _, _ -> :ok
      end

      :ok
  end

  defp await_claim(operation, sentinel, sentinel_ref, deadline) do
    timeout = remaining(deadline)

    if timeout <= 0 do
      {:error, {:not_submitted, :timeout}}
    else
      receive do
        {^operation, :claimed} ->
          :claimed

        {^operation, :claim_failed} ->
          {:error, {:not_submitted, :admission_failed}}

        {:DOWN, ^sentinel_ref, :process, ^sentinel, _reason} ->
          {:error, {:not_submitted, :retired}}
      after
        timeout -> {:error, {:not_submitted, :timeout}}
      end
    end
  end

  defp do_upstream(
         base,
         integration,
         operation,
         sentinel,
         sentinel_ref,
         tool,
         args,
         deadline,
         progress_token
       ) do
    if remaining(deadline) <= 0 do
      cleanup_sentinel(sentinel, sentinel_ref)
      {:error, {:not_submitted, :timeout}}
    else
      caller = self()
      # Unlinked so killing the worker never kills the caller. The caller
      # monitors the worker and the worker/helper monitor the caller, so no
      # helper survives its owner.
      worker =
        spawn(fn ->
          upstream_worker(caller, operation, base, tool, args, deadline, sentinel, progress_token)
        end)

      worker_ref = Process.monitor(worker)

      await_worker(
        integration,
        operation,
        sentinel,
        sentinel_ref,
        worker,
        worker_ref,
        deadline,
        true
      )
    end
  catch
    :exit, reason -> {:error, {:outcome_unknown, reason}}
  end

  # Owns the upstream handle privately. The calling process never sees it, so
  # suspending the upstream controller cannot block the caller: the caller
  # bounds its wait by the absolute deadline and kills this worker. Cancel is
  # performed here or in its linked helper, never in the original caller.
  defp upstream_worker(caller, operation, base, tool, args, deadline, sentinel, progress_token) do
    if not Process.alive?(caller) or remaining(deadline) <= 0 do
      send(caller, {operation, {:upstream_result, {:error, {:not_submitted, :timeout}}}})
    else
      worker = self()

      watcher =
        spawn_link(fn -> watch_startup(worker, caller, sentinel, deadline) end)

      upstream =
        try do
          McpHouse.Client.start_tool_call(base, tool, args,
            timeout: max(remaining(deadline), 1),
            submission_errors: true,
            progress_token: progress_token
          )
        catch
          :exit, reason ->
            send(caller, {operation, {:upstream_result, {:error, {:outcome_unknown, reason}}}})
            exit(:normal)
        end

      send(watcher, {:started, worker, upstream})

      timeout = remaining(deadline)

      result =
        if timeout <= 0 do
          {:error, :await_timeout}
        else
          try do
            McpHouse.Client.await(upstream, timeout)
          catch
            :exit, reason -> {:error, {:outcome_unknown, reason}}
          end
        end

      final =
        case result do
          {:error, :await_timeout} ->
            _ = try_cancel(upstream)

            try do
              McpHouse.Client.await(upstream, remaining(deadline))
            catch
              :exit, reason -> {:error, {:outcome_unknown, reason}}
            end

          other ->
            other
        end

      if Process.alive?(caller) do
        send(caller, {operation, {:upstream_result, final}})
      end
    end
  end

  # Cancels when the sentinel dies (retirement, abrupt GET loss, caller/host
  # death) while the worker awaits. A clean GET completion leaves the sentinel
  # alive, so the POST continues. Kills a blocked worker when its owner dies
  # and exits when the worker is done to avoid leaks.
  defp watch_startup(worker, caller, sentinel, deadline) do
    worker_ref = Process.monitor(worker)
    caller_ref = Process.monitor(caller)
    sentinel_ref = if is_pid(sentinel), do: Process.monitor(sentinel), else: nil

    receive do
      {:started, ^worker, upstream} ->
        watch_call(worker, worker_ref, caller_ref, sentinel_ref, upstream, deadline)

      {:DOWN, ^worker_ref, :process, _, _} ->
        :ok

      {:DOWN, ref, :process, _, _} when ref == caller_ref or ref == sentinel_ref ->
        Process.exit(worker, :kill)
    after
      remaining(deadline) -> Process.exit(worker, :kill)
    end
  end

  defp watch_call(worker, worker_ref, caller_ref, sentinel_ref, upstream, deadline) do
    receive do
      {:DOWN, ^worker_ref, :process, ^worker, _reason} ->
        :ok

      {:DOWN, ^caller_ref, :process, _caller, _reason} ->
        if is_pid(worker) and Process.alive?(worker), do: Process.exit(worker, :kill)
        :ok

      {:DOWN, ^sentinel_ref, :process, _sentinel, _reason} ->
        canceller = spawn_link(fn -> try_cancel(upstream) end)

        receive do
          {:DOWN, ^worker_ref, :process, ^worker, _} -> :ok
          {:DOWN, ^caller_ref, :process, _caller, _} -> Process.exit(worker, :kill)
        after
          remaining(deadline) -> Process.exit(worker, :kill)
        end

        Process.exit(canceller, :kill)
    after
      remaining(deadline) -> Process.exit(worker, :kill)
    end
  end

  defp try_cancel(upstream) do
    try do
      McpHouse.Client.cancel(upstream)
    catch
      :exit, _reason -> :ok
    end
  end

  defp await_worker(
         integration,
         operation,
         sentinel,
         sentinel_ref,
         worker,
         worker_ref,
         deadline,
         sentinel_alive?
       ) do
    timeout = remaining(deadline)

    if timeout <= 0 do
      if is_pid(worker) and Process.alive?(worker), do: Process.exit(worker, :kill)
      Process.demonitor(worker_ref, [:flush])
      cleanup_sentinel(sentinel, sentinel_ref)
      {:error, {:outcome_unknown, :timeout}}
    else
      receive do
        {^operation, {:upstream_result, result}} ->
          Process.demonitor(worker_ref, [:flush])
          if is_pid(worker) and Process.alive?(worker), do: Process.exit(worker, :kill)
          cleanup_sentinel_sync(sentinel, sentinel_ref, deadline)
          finish_claimed(integration, operation, result, deadline)

        {:DOWN, ^worker_ref, :process, ^worker, _reason} ->
          cleanup_sentinel(sentinel, sentinel_ref)
          {:error, {:outcome_unknown, :worker_down}}

        {:DOWN, ^sentinel_ref, :process, ^sentinel, _reason} when sentinel_alive? ->
          await_worker(integration, operation, nil, nil, worker, worker_ref, deadline, false)
      after
        timeout ->
          if is_pid(worker) and Process.alive?(worker), do: Process.exit(worker, :kill)
          Process.demonitor(worker_ref, [:flush])
          cleanup_sentinel(sentinel, sentinel_ref)
          {:error, {:outcome_unknown, :timeout}}
      end
    end
  end

  defp finish_claimed(integration, operation, result, deadline) do
    case SessionLifecycle.finish_operation(integration, operation, deadline, false) do
      :ok ->
        if remaining(deadline) > 0, do: result, else: {:error, {:outcome_unknown, :timeout}}

      _retired ->
        case result do
          {:error, {:not_submitted, _reason}} -> result
          _submitted -> {:error, {:outcome_unknown, :retired}}
        end
    end
  catch
    :exit, reason -> {:error, {:outcome_unknown, reason}}
  end

  defp cleanup_sentinel(sentinel, sentinel_ref) do
    if is_reference(sentinel_ref), do: Process.demonitor(sentinel_ref, [:flush])
    if is_pid(sentinel) and Process.alive?(sentinel), do: Process.exit(sentinel, :kill)
    :ok
  end

  defp cleanup_sentinel_sync(nil, _ref, _deadline), do: :ok
  defp cleanup_sentinel_sync(_sentinel, nil, _deadline), do: :ok

  defp cleanup_sentinel_sync(sentinel, sentinel_ref, deadline) when is_pid(sentinel) do
    if Process.alive?(sentinel) do
      ref = Process.monitor(sentinel)
      Process.exit(sentinel, :kill)

      receive do
        {:DOWN, ^ref, :process, ^sentinel, _reason} -> :ok
      after
        remaining(deadline) ->
          Process.demonitor(ref, [:flush])
          :ok
      end
    else
      :ok
    end

    if is_reference(sentinel_ref), do: Process.demonitor(sentinel_ref, [:flush])
    :ok
  end

  defp transport(integration) when is_pid(integration) do
    case Registry.lookup(Vxpipe.MCP.ConnectionRegistry, {:transport_workers, integration}) do
      [{pid, _}] when is_pid(pid) -> pid
      _ -> nil
    end
  catch
    :exit, _reason -> nil
  end

  defp transport(_integration), do: nil

  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)
end
