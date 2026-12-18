defmodule Vxpipe.Gateway.Telephony.SIP.Trunk do
  @moduledoc "Owns a single tenant SIP account, its registration and the dispatcher."
  use GenServer
  require Logger

  alias Vxpipe.Calls.TelephonyServices
  alias Vxpipe.Gateway.Telephony.{LegRegistry, ServiceRegistry, SIP}
  alias Vxpipe.Gateway.Telephony.SIP.{Asterisk, Owner, Registration}

  def start_link({config, ingress}), do: GenServer.start_link(__MODULE__, {config, ingress})

  def start_link(options) do
    service = Keyword.fetch!(options, :service)
    GenServer.start_link(__MODULE__, options, name: via(service.adapter_options))
  end

  def port(trunk), do: GenServer.call(trunk, :port)

  def retire(pid), do: GenServer.cast(pid, :retire)
  def relabel(pid, account), do: GenServer.cast(pid, {:relabel, account})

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
       options[:sip_credential_id], options[:peer_key]}

  @impl true
  def init({config, ingress}) do
    Process.flag(:trap_exit, true)
    Process.flag(:sensitive, true)

    case Asterisk.track(config) do
      {:ok, monitor} ->
        {:ok, %{config: config, ingress: ingress, delay: 1000, directory_monitor: monitor},
         {:continue, :provision}}

      {:error, reason} ->
        {:stop, reason}
    end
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
    Asterisk.update(pending.config, :registering)

    with {:ok, service} <- resolve(pending.config, pending.ingress),
         {:ok, options} <- provision(service, pending),
         {:ok, state} <- open(options) do
      case Registry.register(LegRegistry, key(service.adapter_options), nil) do
        {:ok, _} ->
          Asterisk.update(pending.config, :registered)

          {:noreply,
           Map.merge(state, %{
             directory_monitor: pending.directory_monitor,
             dialogs: MapSet.new(),
             draining: false
           })}

        {:error, _} ->
          {:stop, :already_registered, state}
      end
    else
      {:stop, :rejected} -> retry(pending, :rejected)
      _ -> retry(pending, :unreachable)
    end
  end

  defp retry(pending, status) do
    Asterisk.update(pending.config, status)
    policy = if pending.config[:provider] == :asterisk, do: status, else: :unreachable

    case Registration.retry(policy, pending.delay) do
      :park ->
        Logger.warning("SIP registration rejected, awaiting a new credential revision")
        {:noreply, %{pending | delay: nil}}

      interval ->
        Logger.warning("SIP listener unavailable, retrying tenant service and registration")
        Process.send_after(self(), :provision, interval)
        {:noreply, %{pending | delay: min(pending.delay * 2, 30000)}}
    end
  end

  defp provision(service, pending) do
    options = [service: service, ingress: pending.ingress.handler] ++ pending.config
    id = service.adapter_options[:sip_credential_id]

    repository =
      Keyword.take(pending.ingress.registry.repository_options, [:telephony_service_repository])

    result =
      cond do
        service.identity.provider == :asterisk ->
          Asterisk.Login.credential(options[:revision], Map.new(options), repository)

        is_binary(id) and SIP.Configuration.telnyx?(options) ->
          Registration.credential(
            options[:tenant],
            options[:name],
            id,
            repository,
            options[:domain]
          )

        true ->
          {:ok, nil}
      end

    with {:ok, credential} <- result do
      {:ok, Keyword.put(options, :credential, credential)}
    end
  end

  defp resolve(config, ingress) do
    trunk = config[:trunk]

    with {:ok, snapshot} <-
           TelephonyServices.resolve(
             config[:tenant],
             config[:name],
             ingress.registry.repository_options
           ),
         {:ok, service} <- ServiceRegistry.configure(ingress.registry, snapshot),
         true <- service.identity.provider == Keyword.get(config, :provider, :telnyx),
         true <- service.identity.scope == {:tenant, config[:tenant]},
         true <- service.identity.service_id == config[:name],
         true <- service.identity.provider == :asterisk or is_binary(service.outbound_number),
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

      options[:service].identity.provider == :asterisk ->
        if Asterisk.approved?(options),
          do: open_registered(Map.new(options), Asterisk.Login.locator(options[:revision])),
          else: {:stop, :unapproved_sip_server}

      transport == :udp and SIP.Configuration.local?(options) ->
        open_local(options)

      SIP.Configuration.telnyx?(options) ->
        SIP.TelnyxRegistrar.connect(options[:peers], fn peer ->
          open_registered(Map.new(Keyword.put(options, :peers, [peer])), login)
        end)

      true ->
        {:stop, :insecure_sip_transport}
    end
  end

  defp open_registered(
         %{credential: %Sipper.Credential{source: {:resolver, _, id}} = credential} = config,
         id
       ) do
    settings = Registration.settings(config, credential)
    config = config |> Map.delete(:credential) |> Map.put_new(:username, credential.username)

    with {:ok, pid} <- start_account(settings) do
      case Registration.listen(pid, config.peers, Map.get(config, :provider, :telnyx)) do
        {:ok, binding, port} ->
          {:ok,
           Map.merge(config, %{
             account: pid,
             monitor: Sipper.monitor(pid),
             local_port: port,
             registration: binding
           })}

        {:error, status} ->
          Sipper.close(pid, 2500)
          {:stop, status}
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
  def handle_cast({:relabel, account}, %{config: config} = pending) do
    labels = [numbers: [account.extension || account.id], revision: account]
    {:noreply, %{pending | config: Keyword.merge(config, labels)}}
  end

  def handle_cast({:relabel, account}, state),
    do: {:noreply, %{state | numbers: [account.extension || account.id], revision: account}}

  def handle_cast(:retire, %{delay: _} = pending) do
    Asterisk.untrack(pending.config[:tenant], pending.config[:trunk])
    {:stop, :normal, pending}
  end

  def handle_cast(:retire, state) do
    Registry.unregister(LegRegistry, key(state.service.adapter_options))
    Asterisk.untrack(state.tenant, state.trunk)
    drain(%{state | draining: true})
  end

  defp drain(%{draining: true} = state) do
    if MapSet.size(state.dialogs) == 0 do
      if Map.has_key?(state, :registration), do: Registration.unregister(state.registration)
      {:stop, :normal, state}
    else
      {:noreply, state}
    end
  end

  defp drain(state), do: {:noreply, state}

  @impl true
  def handle_call(:port, _, %{delay: _} = state), do: {:reply, {:error, :unavailable}, state}
  def handle_call(:port, _, state), do: {:reply, state.local_port, state}

  def handle_call({:dial, _}, _, %{draining: true} = state),
    do: {:reply, {:error, :sip_trunk_unavailable}, state}

  def handle_call({:dial, dial}, _, state) do
    result = start_dialog(state, dial)
    {:reply, Owner.submission(result), track_dialog(state, result)}
  end

  defp start_dialog(state, dial) do
    config = Map.drop(state, [:dialogs, :directory_monitor])
    DynamicSupervisor.start_child(SIP.Supervisor, {Owner, {config, dial}})
  end

  defp track_dialog(%{provider: :asterisk} = state, {:ok, pid}) do
    %{state | dialogs: MapSet.put(state.dialogs, Process.monitor(pid))}
  end

  defp track_dialog(state, _), do: state

  @impl true
  def handle_info(:provision, %{delay: nil} = state) do
    {:noreply, state}
  end

  def handle_info(:provision, %{delay: _} = state), do: {:noreply, state, {:continue, :provision}}

  def handle_info({:DOWN, ref, :process, _, _}, %{monitor: ref} = state),
    do: {:stop, :account_down, state}

  def handle_info({:DOWN, ref, :process, _, _}, %{directory_monitor: ref} = state)
      when is_reference(ref), do: {:stop, :normal, state}

  def handle_info({:DOWN, ref, :process, _, _}, %{dialogs: dialogs} = state),
    do: drain(%{state | dialogs: MapSet.delete(dialogs, ref)})

  def handle_info({:sipper_registration, binding, {event, _}}, %{registration: binding} = state)
      when event in [:lost, :ended], do: {:stop, :registration_lost, state}

  def handle_info({:sipper_incoming, invitation, _}, %{draining: true} = state) do
    Sipper.decline(invitation, :declined)
    {:noreply, state}
  end

  def handle_info({:sipper_incoming, invitation, admission}, state) do
    with {:ok, incoming} <- SIP.Incoming.new(state, invitation, admission),
         {:ok, owner} <- start_dialog(state, incoming),
         :ok <- Sipper.ring(invitation),
         :ok <- Sipper.assign(invitation, owner) do
      {:noreply, track_dialog(state, {:ok, owner})}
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
