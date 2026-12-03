defmodule Vxpipe.MCP.DiscoveryIO do
  @moduledoc "Binds metadata DNS/HTTP work to the lifetime of its preflight owner."

  def options(options) do
    owner = self()
    resolver = Keyword.get(options, :dns_resolver, Vxpipe.MCP.OAuthDns)
    client = Keyword.get(options, :http_client, Vxpipe.MCP.OAuthHttpClient)

    options
    |> Keyword.put(:dns_resolver, fn host, timeout ->
      run(owner, fn -> invoke(resolver, :resolve, [host, timeout]) end)
    end)
    |> Keyword.put(:http_client, fn uri, address, opts ->
      run(owner, fn -> invoke(client, :get, [uri, address, opts]) end)
    end)
  end

  def run(owner, operation) do
    parent = self()

    if owner == parent do
      run_self(operation, parent)
    else
      run_owned(owner, parent, operation)
    end
  end

  defp run_self(operation, parent) do
    result_ref = make_ref()
    worker = spawn_link(fn -> send(parent, {result_ref, safely(operation)}) end)
    worker_monitor = Process.monitor(worker)

    receive do
      {^result_ref, result} ->
        Process.demonitor(worker_monitor, [:flush])
        result

      {:DOWN, ^worker_monitor, :process, ^worker, _reason} ->
        {:error, :cancelled}
    end
  end

  defp run_owned(owner, parent, operation) do
    owner_monitor = Process.monitor(owner)
    result_ref = make_ref()
    worker = spawn_link(fn -> send(parent, {result_ref, safely(operation)}) end)
    worker_monitor = Process.monitor(worker)

    receive do
      {^result_ref, result} ->
        Process.demonitor(owner_monitor, [:flush])
        Process.demonitor(worker_monitor, [:flush])
        result

      {:DOWN, ^worker_monitor, :process, ^worker, _reason} ->
        Process.demonitor(owner_monitor, [:flush])
        {:error, :cancelled}

      {:DOWN, ^owner_monitor, :process, ^owner, _reason} ->
        Process.unlink(worker)
        Process.exit(worker, :kill)
        await_worker_down(worker_monitor, worker)
        {:error, :cancelled}
    end
  end

  defp safely(operation) do
    operation.()
  rescue
    _error -> {:error, :discovery_io_failed}
  catch
    _kind, _reason -> {:error, :discovery_io_failed}
  end

  defp await_worker_down(monitor, pid) do
    receive do
      {:DOWN, ^monitor, :process, ^pid, _} -> :ok
    after
      5_000 -> Process.demonitor(monitor, [:flush])
    end
  end

  defp invoke(callback, _function, arguments) when is_function(callback),
    do: apply(callback, arguments)

  defp invoke(module, function, arguments), do: apply(module, function, arguments)
end
