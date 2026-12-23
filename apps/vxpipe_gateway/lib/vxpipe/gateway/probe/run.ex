defmodule Vxpipe.Gateway.Probe.Run do
  @moduledoc """
  One local, supervised owner per approved diagnostic. The plan carries the
  diagnostic marker, so losing this owner disables redemption and evidence.
  """
  use GenServer, restart: :temporary
  alias Vxpipe.Calls
  alias Vxpipe.Calls.ProbePolicy
  alias Vxpipe.Gateway.{CallHangup, Probe}
  alias Vxpipe.Gateway.Probe.{Evidence, Grant}

  @registry Probe.Registry
  @denied {:error, :probe_denied}
  @retention 300_000
  @check 1000

  def prepare(grant, credential, options) do
    args = Map.merge(grant, %{credential: credential, options: options})

    case DynamicSupervisor.start_child(Probe.Supervisor, {__MODULE__, args}) do
      {:ok, pid} -> GenServer.call(pid, :prepare, 15_000)
      {:error, {:already_started, _}} -> {:error, :probe_conflict}
      {:error, :duplicate} -> {:error, :probe_conflict}
      _ -> @denied
    end
  catch
    :exit, _ -> @denied
  end

  def incoming(tenant, service, event, nonce, options) do
    key = {:nonce, tenant, event.provider_connection_id, Grant.digest(nonce)}
    GenServer.call(via(key), {:incoming, service, event, options}, 10_000)
  catch
    :exit, _ -> @denied
  end

  def bind_sip(claim, binding) do
    if ProbePolicy.probe?(claim.call) do
      invoke(claim.call.tenant_key, claim.call.id, {:sip, claim.remote_attempt_id, binding})
    else
      :ok
    end
  end

  def admit(claim) do
    if ProbePolicy.probe?(claim.call) do
      invoke(
        claim.call.tenant_key,
        claim.call.id,
        {:admit, claim.token_id, claim.call.plan_digest}
      )
    else
      :ok
    end
  end

  def bind(claim, incarnation_id) do
    if ProbePolicy.probe?(claim.call) do
      invoke(claim.call.tenant_key, claim.call.id, {:bind, claim.token_id, incarnation_id})
    else
      :ok
    end
  end

  def access(actor, call_id, secret, action) do
    invoke(actor.tenant_key, call_id, {:access, actor, Grant.digest(secret), action})
  end

  defp invoke(tenant, id, operation) do
    GenServer.call(via({:call, tenant, id}), operation, 5000)
  catch
    :exit, _ -> @denied
  end

  defp via(key), do: {:via, Registry, {@registry, key}}
  defp active(state), do: {:active, state.actor.tenant_key, state.name}

  def start_link(args), do: GenServer.start_link(__MODULE__, args, name: via(active(args)))

  @impl true
  def init(args) do
    key = {:request, args.actor.tenant_key, args.name, args.request}

    case Registry.register(@registry, key, nil) do
      {:ok, _} ->
        Process.send_after(self(), :orphan, 20_000)
        {:ok, Map.put(args, :phase, :reserved)}

      _ ->
        {:stop, :duplicate}
    end
  end

  @impl true
  def handle_call(:prepare, _from, %{phase: :reserved} = state) do
    opts = Keyword.put(state.options, :diagnostic_profile, state.profile)

    with true <- Grant.current?(state),
         {:ok, call, token, nonce} <- reserve(state, opts),
         {:ok, peer} <- Vxpipe.CallEngine.Diagnostics.ProbePolicy.peer_scope(call.plan),
         {:ok, _} <- Registry.register(@registry, {:call, call.tenant_key, call.id}, nil) do
      secret = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
      state = prepared(state, call, token, secret, peer)
      watch(state)
      schedule()
      reply = response(state, secret)

      if nonce do
        waiting = %{state | phase: :waiting}

        reply =
          Map.merge(reply, %{sip_nonce: nonce, sip_extension: state.profile["sip_extension"]})

        {:reply, {:ok, call, nil, reply}, waiting}
      else
        {:reply, {:ok, call, token, reply}, state}
      end
    else
      _ -> {:stop, :normal, @denied, state}
    end
  end

  def handle_call({:incoming, service, event, options}, _, %{phase: :waiting} = state) do
    scope = state.scope

    opts =
      Keyword.merge(options,
        diagnostic_profile: state.profile,
        probe_actor: state.actor,
        call_id_generator: fn -> scope.call_id end
      )

    with true <- valid?(state),
         {:ok, claim} <-
           Calls.claim_incoming_telephony({:tenant, scope.tenant_key}, service, event, opts),
         true <- claim.call.id == scope.call_id and ProbePolicy.probe?(claim.call),
         {:ok, peer} <- Vxpipe.CallEngine.Diagnostics.ProbePolicy.peer_scope(claim.call.plan) do
      call = claim.call

      updated = %{
        state
        | phase: :admitting,
          token: event.remote_attempt_id,
          plan: call.plan_digest,
          scope: scope(state, call, peer)
      }

      {:reply, {:ok, claim}, updated}
    else
      _ -> revoke(state)
    end
  end

  def handle_call({:sip, attempt, binding}, _, %{phase: :admitting, token: attempt} = state) do
    scope = state.scope

    if valid?(state) and sip_binding?(state, binding) do
      scope =
        Map.merge(scope, %{
          incarnation_id: binding.incarnation_id,
          connection_id: binding.client_state_leg_id
        })

      handle = Evidence.open(scope, state.cap - now())
      {:reply, :ok, %{state | phase: :running, scope: scope, capture: handle}}
    else
      revoke(state)
    end
  end

  def handle_call({:admit, token, plan}, _, %{phase: :prepared, token: token, plan: plan} = state) do
    if valid?(state) do
      {:reply, :ok, %{state | phase: :admitting}}
    else
      revoke(state)
    end
  end

  def handle_call({:bind, token, inc}, _, %{phase: :admitting, token: token} = state)
      when is_binary(inc) and byte_size(inc) > 0 do
    if valid?(state) do
      scope = Map.put(state.scope, :incarnation_id, inc)
      handle = Evidence.open(scope, state.cap - now())
      {:reply, :ok, %{state | phase: :running, scope: scope, capture: handle}}
    else
      revoke(state)
    end
  end

  def handle_call({:access, actor, digest, action}, _, state) do
    owner = actor == state.actor
    correct = Plug.Crypto.secure_compare(digest, state.digest)
    current = Grant.current?(state)
    fresh = fresh?(state)

    cond do
      Grant.allowed?(owner, correct, fresh, current) -> access(state, action)
      not fresh or not current -> revoke(state)
      true -> {:reply, @denied, state}
    end
  end

  def handle_call(_, _, state), do: {:reply, @denied, state}

  @impl true
  def handle_info(:orphan, %{phase: :reserved} = state), do: {:stop, :normal, state}
  def handle_info(:orphan, state), do: {:noreply, state}

  def handle_info(:tick, state) do
    case refresh(state) do
      {:ok, updated} ->
        schedule()
        {:noreply, updated}

      :deny ->
        {:stop, :normal, invalidate(state)}
    end
  end

  @impl true
  def format_status(status) do
    status
    |> Map.put(:state, :probe_grant)
    |> Map.put(:message, :redacted)
    |> Map.put(:reason, :redacted)
    |> Map.put(:log, [])
  end

  defp access(state, action) do
    case refresh(state) do
      {:ok, updated} -> respond(updated, action)
      :deny -> revoke(state)
    end
  end

  defp respond(%{phase: :ended} = state, :renew), do: {:reply, @denied, state}

  defp respond(state, :renew) do
    updated = %{state | lease: min(now() + state.profile["lease_ms"], state.cap)}
    {:reply, {:ok, %{lease_ms: max(updated.lease - now(), 0)}}, updated}
  end

  defp respond(state, :read) do
    result = Evidence.report(state)
    if valid?(state), do: {:reply, {:ok, result}, state}, else: revoke(state)
  end

  defp reserve(%{profile: %{"transport" => "sip"}} = state, opts) do
    nonce = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
    key = {:nonce, state.actor.tenant_key, state.profile["participant"], Grant.digest(nonce)}

    with {:ok, call} <- Calls.ProbeReservation.preview(state.actor, state.profile, opts),
         {:ok, _} <- Registry.register(@registry, key, nil) do
      {:ok, call, nil, nonce}
    end
  end

  defp reserve(state, opts) do
    with {:ok, call, token} <-
           Calls.prepare_call(state.actor, state.profile["participant"], %{}, opts) do
      {:ok, call, token, nil}
    end
  end

  defp sip_binding?(%{scope: scope} = state, binding) do
    binding.provider == :asterisk and binding.remote_attempt_id == state.token and
      binding.tenant_id == scope.tenant_key and binding.call_id == scope.call_id and
      binding.room_id == scope.room_id and binding.participant_id == scope.participant_id and
      binding.provider_connection_id == state.profile["participant"] and
      is_binary(binding.incarnation_id) and is_binary(binding.client_state_leg_id)
  end

  defp scope(state, call, peer) do
    plan = call.plan

    Map.merge(peer, %{
      tenant_key: call.tenant_key,
      call_id: call.id,
      room_id: call.room_id,
      participant_id: Map.fetch!(plan.participants, plan.entry_caller).participant_id,
      agent_ids: for({_, %{kind: :agent, participant_id: id}} <- plan.participants, do: id),
      recording: ProbePolicy.recording?(plan, state.profile)
    })
  end

  defp prepared(state, call, token, secret, peer) do
    scope = scope(state, call, peer)
    plan = call.plan
    cap = now() + plan.max_duration_ms

    Map.merge(state, %{
      phase: :prepared,
      digest: Grant.digest(secret),
      token: token && token.id,
      plan: call.plan_digest,
      scope: scope,
      cap: cap,
      lease: min(now() + state.profile["lease_ms"], cap),
      duration: plan.max_duration_ms,
      capture: nil
    })
  end

  defp response(state, secret) do
    %{
      grant: secret,
      profile: state.name,
      revision: state.profile["revision"],
      recording: state.scope.recording,
      transcription: true,
      voice_id: state.profile["voice_id"],
      max_characters: state.profile["max_characters"],
      lease_ms: state.lease - now(),
      max_duration_ms: state.duration
    }
  end

  defp refresh(%{phase: phase} = state) when phase in [:waiting, :ended] do
    if valid?(state), do: {:ok, state}, else: :deny
  end

  defp refresh(state) do
    scope = state.scope

    with true <- Grant.current?(state),
         {:ok, call} <- Calls.fetch_call(scope.tenant_key, scope.call_id, state.options),
         true <- call.plan_digest == state.plan and call.room_id == scope.room_id,
         true <- Map.get(scope, :incarnation_id, call.incarnation_id) == call.incarnation_id do
      cond do
        call.state in [:ended, :failed] -> finish(state, call)
        fresh?(state) -> {:ok, state}
        true -> :deny
      end
    else
      _ -> :deny
    end
  end

  defp finish(state, call) do
    Evidence.finish(state.capture)
    Registry.unregister(@registry, active(state))

    elapsed =
      if call.ended_at,
        do: max(0, DateTime.diff(DateTime.utc_now(), call.ended_at, :millisecond)),
        else: 0

    until = now() + @retention - elapsed
    if until > now(), do: {:ok, %{state | phase: :ended, cap: until, lease: until}}, else: :deny
  end

  defp revoke(state), do: {:stop, :normal, @denied, invalidate(state)}

  defp invalidate(state) do
    Evidence.close(state.capture)
    state
  end

  # A separate supervised monitor also cancels the exact durable call on a
  # sudden worker exit. The pinned engine timeout remains a second hard cap.
  defp watch(state) do
    owner = self()
    %{actor: actor, options: options, scope: scope} = state

    {:ok, _} =
      Task.Supervisor.start_child(Vxpipe.Gateway.AdmissionTaskSupervisor, fn ->
        monitor = Process.monitor(owner)

        receive do
          {:DOWN, ^monitor, :process, ^owner, _} ->
            CallHangup.request(actor, scope.tenant_key, scope.call_id, options)
        end
      end)
  end

  defp valid?(state), do: fresh?(state) and Grant.current?(state)
  defp fresh?(state), do: not Grant.expired?(now(), state.lease, state.cap)
  defp now, do: System.monotonic_time(:millisecond)
  defp schedule, do: Process.send_after(self(), :tick, @check)
end
