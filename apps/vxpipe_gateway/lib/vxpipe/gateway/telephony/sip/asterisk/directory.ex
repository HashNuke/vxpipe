defmodule Vxpipe.Gateway.Telephony.SIP.Asterisk.Directory do
  @moduledoc "Reconciles approved PBX account revisions with supervised SIP registrations."
  use GenServer

  alias Vxpipe.Calls.SIPAccounts
  alias Vxpipe.Gateway.HTTP.TelephonyIngressConfig
  alias Vxpipe.Gateway.Telephony.SIP
  alias Vxpipe.Gateway.Telephony.SIP.Asterisk.Server

  def children([], _), do: []

  def children(entries, http) do
    ingress =
      http
      |> Keyword.get(:telephony, [])
      |> Keyword.put(:enabled, true)
      |> TelephonyIngressConfig.init()

    [{__MODULE__, {Server.parse!(entries), ingress}}]
  end

  def start_link(args), do: GenServer.start_link(__MODULE__, args, name: __MODULE__)

  def refresh, do: GenServer.cast(__MODULE__, :refresh)

  @impl true
  def handle_cast(:refresh, state), do: {:noreply, state, {:continue, :refresh}}

  @impl true
  def init({servers, ingress}) do
    {:ok, %{servers: servers, ingress: ingress, workers: %{}, timer: nil}, {:continue, :refresh}}
  end

  @impl true
  def handle_continue(:refresh, state) do
    if state.timer, do: Process.cancel_timer(state.timer)

    {workers, interval} =
      case active(state.ingress.registry.repository_options) do
        {:ok, accounts} -> {reconcile(state, accounts), 30_000}
        _ -> {state.workers, 2_000}
      end

    timer = Process.send_after(self(), :refresh, interval)
    {:noreply, %{state | workers: workers, timer: timer}}
  end

  defp active(options) do
    SIPAccounts.active(options)
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end

  @impl true
  def handle_info(:refresh, state), do: {:noreply, state, {:continue, :refresh}}

  def handle_info({:DOWN, ref, :process, _, _}, state) do
    case Enum.find(state.workers, fn {_, worker} -> worker.monitor == ref end) do
      {key, worker} ->
        next = %{state | workers: Map.delete(state.workers, key)}

        if worker.retiring do
          {:noreply, next, {:continue, :refresh}}
        else
          Process.send_after(self(), :refresh, 2_000)
          {:noreply, next}
        end

      nil ->
        {:noreply, state}
    end
  end

  defp reconcile(state, accounts) do
    desired =
      for account <- accounts,
          {:ok, peer} <- [Server.lookup(state.servers, account.server, account.port)],
          into: %{} do
        {{account.tenant_key, account.id}, {account, peer}}
      end

    retained =
      Map.new(state.workers, fn {key, worker} ->
        {key, reconcile_worker(worker, Map.get(desired, key))}
      end)

    desired
    |> Map.drop(Map.keys(retained))
    |> Enum.reduce(retained, fn {key, {account, peer}}, workers ->
      case start_account(account, peer, state.ingress) do
        {:ok, pid} ->
          worker = %{
            pid: pid,
            monitor: Process.monitor(pid),
            version: account.version,
            credential_revision: account.credential_revision,
            retiring: false
          }

          Map.put(workers, key, worker)

        _ ->
          workers
      end
    end)
  end

  defp reconcile_worker(%{retiring: true} = worker, _), do: worker

  defp reconcile_worker(worker, {account, _})
       when account.credential_revision == worker.credential_revision do
    if account.version != worker.version, do: SIP.Trunk.relabel(worker.pid, account)
    %{worker | version: account.version}
  end

  defp reconcile_worker(worker, _) do
    SIP.Trunk.retire(worker.pid)
    %{worker | retiring: true}
  end

  defp start_account(account, peer, ingress) do
    config =
      [
        provider: :asterisk,
        tenant: account.tenant_key,
        name: account.service,
        trunk: account.id,
        username: account.username,
        numbers: [account.extension || account.id],
        revision: account,
        directory: self()
      ] ++ Map.to_list(peer)

    spec =
      Supervisor.child_spec({SIP.Trunk, {config, ingress}}, restart: :temporary, shutdown: 14_000)

    DynamicSupervisor.start_child(SIP.Supervisor, spec)
  end
end
