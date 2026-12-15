defmodule Vxpipe.Gateway.Telephony.SIP.Trunk do
  @moduledoc "Owns a single tenant SIP account, its registration and the dispatcher."
  use GenServer
  require Logger

  alias Vxpipe.Gateway.Telephony.{LegRegistry, SIP}
  alias Vxpipe.Gateway.Telephony.SIP.{Owner, Registration}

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
    do:
      {__MODULE__, options[:tenant], options[:service], options[:trunk], options[:from],
       options[:sip_credential_id]}

  @impl true
  def init({config, ingress}) do
    Process.flag(:trap_exit, true)
    Process.flag(:sensitive, true)
    {:ok, %{config: config, ingress: ingress, delay: 1000}, {:continue, :provision}}
  end

  def init(options) do
    Process.flag(:trap_exit, true)
    Process.flag(:sensitive, true)
    open(options)
  end

  # Gateway can start before the repository. Never bind a port or accept a
  # dial until the tenant service is available and the trunk ID matches.
  @impl true
  def handle_continue(:provision, pending) do
    with {:ok, service} <- resolve(pending.config, pending.ingress),
         {:ok, options} <- provision(service, pending),
         {:ok, state} <- open(options) do
      {:ok, _} = Registry.register(LegRegistry, key(service.adapter_options), nil)
      {:noreply, state}
    else
      _ ->
        Logger.warning("SIP listener unavailable, retrying tenant service and registration")
        Process.send_after(self(), :provision, pending.delay)
        {:noreply, %{pending | delay: min(pending.delay * 2, 30000)}}
    end
  end

  defp provision(service, pending) do
    options = [service: service, ingress: pending.ingress.handler] ++ pending.config
    id = service.adapter_options[:sip_credential_id]

    if is_binary(id) and SIP.Configuration.telnyx?(options) do
      repository =
        Keyword.take(pending.ingress.registry.repository_options, [:telephony_service_repository])

      with {:ok, credential} <-
             Registration.credential(options[:tenant], options[:name], id, repository) do
        {:ok, Keyword.put(options, :credential, credential)}
      end
    else
      {:ok, options}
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

  @doc false
  def profile_allowed?(:udp, _, false), do: true
  def profile_allowed?(:tls, :srtp, true), do: true
  def profile_allowed?(_, _, _), do: false

  defp open(options) do
    login = options[:service].adapter_options[:sip_credential_id]
    transport = Keyword.get(options, :transport, :udp)

    cond do
      not profile_allowed?(transport, options[:media], not is_nil(login)) ->
        {:stop, :insecure_sip_transport}

      transport == :udp and SIP.Configuration.local?(options) ->
        open_local(options)

      SIP.Configuration.telnyx?(options) ->
        open_registered(Map.new(options), login)

      true ->
        {:stop, :insecure_sip_transport}
    end
  end

  defp open_registered(
         %{credential: %Sipper.Credential{source: {:resolver, _, id}} = credential} = config,
         id
       ) do
    settings = Registration.settings(config, credential)
    config = config |> Map.delete(:credential) |> Map.put(:username, credential.username)

    with {:ok, pid} <- start_account(settings) do
      case Registration.listen(pid, config.peers) do
        {:ok, binding, port} ->
          {:ok,
           Map.merge(config, %{
             account: pid,
             monitor: Sipper.monitor(pid),
             local_port: port,
             registration: binding
           })}

        :error ->
          Sipper.close(pid, 2500)
          {:stop, :sip_registration_unavailable}
      end
    end
  end

  defp open_registered(_, _), do: {:stop, :sip_credentials_unavailable}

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

    with {:ok, pid} <- start_account(settings) do
      case Sipper.listen(pid, self(), peers: config.peers, routing: :loose_proxy) do
        {:ok, port} ->
          {:ok,
           Map.merge(config, %{account: pid, monitor: Sipper.monitor(pid), local_port: port})}

        _ ->
          Sipper.close(pid, 2500)
          {:stop, :sip_listener_unavailable}
      end
    end
  end

  defp start_account(settings) do
    spec = Supervisor.child_spec({Sipper, settings}, restart: :temporary)

    case DynamicSupervisor.start_child(SIP.Supervisor, spec) do
      {:ok, pid} ->
        Process.link(pid)
        {:ok, pid}

      _ ->
        {:stop, :sip_listener_unavailable}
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

  def handle_info({:sipper_registration, binding, {event, _}}, %{registration: binding} = state)
      when event in [:lost, :ended], do: {:stop, :registration_lost, state}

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
