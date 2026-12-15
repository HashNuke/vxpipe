defmodule Vxpipe.Gateway.Telephony.SIP.Trunk do
  @moduledoc "Administrator for one IP-authenticated trunk and originating number."
  use GenServer
  require Logger

  alias Vxpipe.Gateway.Telephony.{LegRegistry, SIP}
  alias Vxpipe.Gateway.Telephony.SIP.Owner

  def start_link({config, ingress}), do: GenServer.start_link(__MODULE__, {config, ingress})

  def start_link(options) do
    service = Keyword.fetch!(options, :service)
    GenServer.start_link(__MODULE__, options, name: via(service.adapter_options))
  end

  def port(trunk), do: GenServer.call(trunk, :port)

  def dial(options, dial) do
    GenServer.call(via(options), {:dial, dial}, 3000)
  catch
    :exit, _ -> {:error, :sip_trunk_unavailable}
  end

  defp via(options) do
    {:via, Registry, {LegRegistry, key(options)}}
  end

  defp key(options),
    do: {__MODULE__, options[:tenant], options[:service], options[:trunk], options[:from]}

  @impl true
  def init({config, ingress}) do
    Process.flag(:trap_exit, true)
    {:ok, %{config: config, ingress: ingress, delay: 1000}, {:continue, :provision}}
  end

  def init(options) do
    Process.flag(:trap_exit, true)
    open(options)
  end

  # Gateway can start before the repository. Never bind a port or accept a
  # dial until the tenant service is available and the trunk ID matches.
  @impl true
  def handle_continue(:provision, pending) do
    case resolve(pending.config, pending.ingress) do
      {:ok, service} ->
        {:ok, _} = Registry.register(LegRegistry, key(service.adapter_options), nil)

        case open([service: service, ingress: pending.ingress.handler] ++ pending.config) do
          {:ok, state} -> {:noreply, state}
          {:stop, reason} -> {:stop, reason, pending}
        end

      {:error, _} ->
        Logger.warning("SIP listener disabled until its tenant service resolves")
        Process.send_after(self(), :provision, pending.delay)
        {:noreply, %{pending | delay: min(pending.delay * 2, 30000)}}
    end
  end

  defp resolve(config, ingress) do
    alias Vxpipe.Calls.TelephonyServices
    alias Vxpipe.Gateway.Telephony.ServiceRegistry
    trunk = config[:trunk]

    with {:ok, snapshot} <-
           TelephonyServices.resolve(
             config[:tenant],
             config[:name],
             ingress.registry.repository_options
           ),
         {:ok, service} <- ServiceRegistry.configure(ingress.registry, snapshot),
         true <- is_binary(service.outbound_number),
         true <-
           authorized?(
             service.identity.connection_type,
             trunk,
             service.identity.provider_connection_id
           ) do
      {:ok, service}
    else
      _ -> {:error, :sip_service_unavailable}
    end
  rescue
    _ -> {:error, :sip_service_unavailable}
  catch
    :exit, _ -> {:error, :sip_service_unavailable}
  end

  @doc false
  def authorized?(:sip, id, id), do: true
  def authorized?(_, _, _), do: false

  defp open(options) do
    if SIP.Configuration.local?(options),
      do: open_local(options),
      else: {:stop, :insecure_sip_transport}
  end

  defp open_local(options) do
    config = Map.new(options)
    [destination | _] = config.peers

    account = [
      aor: "sip:#{config.service.outbound_number}@#{config.domain}",
      next_hop: destination
    ]

    settings =
      [admin: self(), account: account, ip: config.ip, port: config.port] ++
        Keyword.take(options, [:advertised])

    spec = Supervisor.child_spec({Sipper, settings}, restart: :temporary)

    with {:ok, pid} <- DynamicSupervisor.start_child(SIP.Supervisor, spec),
         true <- Process.link(pid),
         {:ok, port} <- Sipper.listen(pid, self(), peers: config.peers, routing: :loose_proxy) do
      {:ok, Map.merge(config, %{account: pid, monitor: Sipper.monitor(pid), local_port: port})}
    else
      {:error, _} -> {:stop, :sip_listener_unavailable}
    end
  end

  @impl true
  def handle_call(:port, _, %{delay: _} = state), do: {:reply, {:error, :unavailable}, state}
  def handle_call(:port, _, state), do: {:reply, state.local_port, state}

  def handle_call({:dial, dial}, _, state) do
    result = DynamicSupervisor.start_child(SIP.Supervisor, {Owner, {state, dial}})
    {:reply, Owner.submission(result), state}
  end

  @impl true
  def handle_info(:provision, %{delay: _} = state), do: {:noreply, state, {:continue, :provision}}

  def handle_info({:DOWN, ref, :process, _, _}, %{monitor: ref} = state),
    do: {:stop, :account_down, state}

  def handle_info({:sipper_incoming, invitation, admission}, state) do
    with {:ok, incoming} <- SIP.Incoming.new(state, invitation, admission),
         {:ok, owner} <- DynamicSupervisor.start_child(SIP.Supervisor, {Owner, {state, incoming}}),
         :ok <- Sipper.ring(invitation),
         :ok <- Sipper.assign(invitation, owner) do
      {:noreply, state}
    else
      _ ->
        Sipper.decline(invitation, :declined)
        {:noreply, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def terminate(_, %{delay: _}), do: :ok

  def terminate(_, state) do
    Sipper.close(state.account, 2500)
  end
end
