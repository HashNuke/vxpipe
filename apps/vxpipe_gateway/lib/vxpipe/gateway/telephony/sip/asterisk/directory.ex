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

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  @impl true
  def init({servers, ingress}) do
    {:ok, %{servers: servers, ingress: ingress, workers: %{}}, {:continue, :refresh}}
  end

  @impl true
  def handle_continue(:refresh, state) do
    workers =
      case active(state.ingress.registry.repository_options) do
        {:ok, accounts} -> reconcile(state, accounts)
        _ -> state.workers
      end

    Process.send_after(self(), :refresh, 2_000)
    {:noreply, %{state | workers: workers}}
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
    workers = Map.reject(state.workers, fn {_, worker} -> worker.monitor == ref end)
    {:noreply, %{state | workers: workers}}
  end

  defp reconcile(state, accounts) do
    desired =
      for account <- accounts,
          {:ok, peer} <- [Server.lookup(state.servers, account.server, account.port)],
          into: %{} do
        {{account.tenant_key, account.id}, {account, peer}}
      end

    retained =
      Map.reject(state.workers, fn {key, worker} ->
        case Map.fetch(desired, key) do
          {:ok, {account, _}} when account.version == worker.version ->
            false

          _ ->
            Process.demonitor(worker.monitor, [:flush])
            SIP.Trunk.retire(worker.pid)
            true
        end
      end)

    desired
    |> Map.drop(Map.keys(retained))
    |> Enum.reduce(retained, fn {key, {account, peer}}, workers ->
      case start_account(account, peer, state.ingress) do
        {:ok, pid} ->
          worker = %{pid: pid, monitor: Process.monitor(pid), version: account.version}
          Map.put(workers, key, worker)

        _ ->
          workers
      end
    end)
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
