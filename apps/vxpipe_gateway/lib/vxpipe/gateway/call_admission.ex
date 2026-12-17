defmodule Vxpipe.Gateway.CallAdmission do
  @moduledoc false

  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.Command.JoinParticipant
  alias Vxpipe.CallEngine.ResolvedCallPlan
  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.CallEngine.Room.Snapshot, as: RoomSnapshot
  alias Vxpipe.Calls

  alias Vxpipe.Calls.{
    AdmissionClaim,
    PreparedCall,
    TelephonyAdmissionClaim,
    TelephonyPlanBindings
  }

  alias Vxpipe.Gateway.CallAdmission.{CallEngineOptions, Cleanup}
  alias Vxpipe.Gateway.Probe.Run
  alias Vxpipe.Gateway.Telephony.SIP.Incoming

  alias Vxpipe.Gateway.Telephony.{
    CallIngressBackend,
    ConfiguredService,
    IncomingLegActivation,
    IncomingLegActivationResult,
    IngressIdentity,
    KeypadInput,
    MediaBinding,
    MediaSupervisor,
    OutgoingLegConnector,
    ServiceRegistry
  }

  @behaviour CallIngressBackend

  @command_timeout_seconds 5

  def authenticate(options, tenant_key, secret) do
    Calls.authenticate(tenant_key, secret, :calls, options)
  end

  def prepare(options, principal, participant_key, initial_variables, ttl_seconds) do
    Calls.prepare_call(
      principal,
      participant_key,
      initial_variables,
      ttl_options(options, ttl_seconds)
    )
  end

  def issue_token(options, principal, call_id, participant_key, ttl_seconds) do
    Calls.issue_join_token(
      principal,
      call_id,
      participant_key,
      ttl_options(options, ttl_seconds)
    )
  end

  def claim_token(options, secret, expected_scope) do
    Calls.claim_join_token(secret, expected_scope, options)
  end

  @doc false
  @spec configure_telephony(keyword(), ServiceRegistry.t(), GenServer.server()) :: keyword()
  def configure_telephony(options, %ServiceRegistry{} = registry, media_admission)
      when is_list(options) do
    connector_options = [
      service_registry: registry,
      media_admission: media_admission,
      media_supervisor: Keyword.get(options, :telephony_media_supervisor, MediaSupervisor)
    ]

    options
    |> Keyword.put(:service_registry, registry)
    |> Keyword.put(:media_admission, media_admission)
    |> Keyword.put_new(:outbound_leg_connector, {OutgoingLegConnector, connector_options})
  end

  def start_call(
        options,
        %AdmissionClaim{call: %PreparedCall{state: :running} = call} = claim
      ) do
    with {:ok, :admit, bound} <- Calls.bind_call_admission(claim, call.incarnation_id, options),
         :ok <- Cleanup.check_running(bound.call) do
      participant = Map.fetch!(bound.call.plan.participants, bound.participant_ref)
      result = admit_running_participant(bound.call, participant)

      case result do
        {kind, participant} when kind in [:joined, :transfer_pending] ->
          if bound.call.gateway_cleanup_required, do: {kind, participant, bound}, else: result

        _unavailable ->
          result
      end
    else
      _unavailable -> {:join_error, :participant_start_failed}
    end
  end

  def start_call(options, claim) do
    participant = Map.fetch!(claim.call.plan.participants, claim.participant_ref)

    if transfer_destination?(participant) do
      {:join_error, :participant_start_failed}
    else
      start_prepared_call(options, claim)
    end
  end

  def release_admission(options, claim), do: Calls.release_admission(claim, options)

  def mark_started(options, claim, incarnation_id, started_at) do
    Calls.mark_call_started(claim, incarnation_id, started_at, options)
  end

  def mark_failed(options, claim, reason) do
    Calls.mark_call_failed(claim, reason, options)
  end

  @impl CallIngressBackend
  def claim_incoming(options, %IngressIdentity{} = identity, %Event{} = event) do
    case Incoming.diagnostic_nonce(identity, event) do
      :ordinary ->
        Calls.claim_incoming_telephony(identity.scope, identity.service_id, event, options)

      {:ok, nonce} ->
        {:tenant, tenant} = identity.scope
        Run.incoming(tenant, identity.service_id, event, nonce, options)

      {:error, _} = error ->
        error
    end
  end

  @impl CallIngressBackend
  def start_incoming(options, %TelephonyAdmissionClaim{} = claim, %ConfiguredService{} = service) do
    if Keyword.get(options, :managed_cleanup, false) == true do
      {:error, :managed_cleanup_requires_admission_owner}
    else
      with :ok <- matching_incoming_service(service, claim),
           :ok <- validate_phone_plan(claim.call.plan, options),
           {:ok, runtime} <- CallEngineOptions.build(options, claim.call) do
        CallEngine.start_call(claim.call.plan, runtime)
      end
    end
  end

  @impl CallIngressBackend
  def start_incoming(options, claim, service, owner, token) do
    with :ok <- matching_incoming_service(service, claim),
         :ok <- validate_phone_plan(claim.call.plan, options) do
      Vxpipe.Gateway.IncomingCallAdmission.start(options, claim, owner, token)
    end
  end

  @impl CallIngressBackend
  def bind_incoming(options, claim, incarnation_id),
    do: Vxpipe.Gateway.IncomingCallAdmission.bind(options, claim, incarnation_id)

  @impl CallIngressBackend
  def identify_incoming(options, service, claim, room, leg) do
    with :ok <- matching_incoming_service(service, claim),
         {:ok, identity} <-
           IncomingLegActivation.identify(
             service,
             claim,
             room.incarnation_id,
             leg,
             telephony_activation_options(options)
           ),
         :ok <- Run.bind_sip(claim, identity.binding) do
      {:ok, identity}
    end
  end

  @impl CallIngressBackend
  def prepare_incoming(options, identity),
    do: IncomingLegActivation.prepare_identity(identity, telephony_activation_options(options))

  @impl CallIngressBackend
  def submit_incoming(_options, prepared),
    do: Vxpipe.Gateway.IncomingCallAdmission.submit(prepared)

  @impl CallIngressBackend
  def release_incoming(_options, claim, token),
    do: Vxpipe.Gateway.IncomingCallAdmission.release(claim, token)

  @impl CallIngressBackend
  def cancel_incoming(_options, claim, token, reason),
    do: Vxpipe.Gateway.IncomingCallAdmission.cancel(claim, token, reason)

  @impl CallIngressBackend
  def end_incoming(_options, service, event, activation, reason),
    do: Vxpipe.Gateway.IncomingCallAdmission.end_leg(service, event, activation, reason)

  @impl CallIngressBackend
  def activate_incoming(
        options,
        %ConfiguredService{} = service,
        %TelephonyAdmissionClaim{} = claim,
        %RoomSnapshot{} = room,
        leg
      )
      when is_pid(leg) do
    with :ok <- matching_incoming_service(service, claim),
         {:ok, %IncomingLegActivationResult{} = activation} <-
           IncomingLegActivation.activate(
             service,
             claim,
             room.incarnation_id,
             leg,
             telephony_activation_options(options)
           ) do
      {:ok, activation}
    else
      {:error, :disabled} -> {:error, :telephony_service_unavailable}
      {:error, :service_not_found} -> {:error, :telephony_service_unavailable}
      {:error, _reason} = error -> error
    end
  end

  @impl CallIngressBackend
  def mark_incoming_started(options, claim, incarnation_id, started_at) do
    Calls.mark_incoming_telephony_started(claim, incarnation_id, started_at, options)
  end

  @impl CallIngressBackend
  def record_caller_recovery(options, claim, phase, command_id, deadline),
    do: Calls.record_caller_recovery(claim, phase, command_id, deadline, options)

  @impl CallIngressBackend
  def mark_incoming_failed(options, claim, reason) do
    Calls.mark_incoming_telephony_failed(claim, reason, options)
  end

  @impl CallIngressBackend
  def handle_live_event(
        options,
        %TelephonyAdmissionClaim{} = claim,
        %IncomingLegActivationResult{binding: %MediaBinding{} = binding},
        source,
        %Event{kind: :media_started, stream_id: stream_id}
      )
      when is_pid(source) and is_binary(stream_id) do
    supervisor = Keyword.get(options, :telephony_media_supervisor, MediaSupervisor)

    case MediaSupervisor.start_session(supervisor, claim, binding, source, stream_id) do
      {:ok, _connection} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  def handle_live_event(
        _options,
        %TelephonyAdmissionClaim{},
        %IncomingLegActivationResult{binding: %MediaBinding{} = binding},
        source,
        %Event{kind: :media} = event
      )
      when is_pid(source) do
    MediaSupervisor.handle_event(binding.client_state_leg_id, source, event)
  end

  def handle_live_event(
        _options,
        %TelephonyAdmissionClaim{},
        %IncomingLegActivationResult{binding: %MediaBinding{} = binding},
        source,
        %Event{kind: :ended}
      )
      when is_pid(source) do
    case CallEngine.end_call(binding.tenant_id, binding.room_id, binding.incarnation_id) do
      :ok -> :ok
      {:error, :room_unavailable} -> :ok
    end
  end

  def handle_live_event(
        _options,
        %TelephonyAdmissionClaim{} = claim,
        %IncomingLegActivationResult{binding: %MediaBinding{} = binding},
        source,
        %Event{kind: :dtmf} = event
      )
      when is_pid(source) do
    KeypadInput.forward(binding, event, ResolvedCallPlan.dtmf_source(claim.call.plan))
  end

  def handle_live_event(_options, %TelephonyAdmissionClaim{}, _activation, source, %Event{})
      when is_pid(source) do
    {:error, :telephony_event_not_supported}
  end

  defp admit_running_participant(
         %PreparedCall{} = call,
         participant
       ) do
    if transfer_destination?(participant) do
      {:transfer_pending, participant}
    else
      join_running_participant(call, participant)
    end
  end

  defp start_prepared_call(options, claim) do
    token = make_ref()

    result =
      with :ok <- validate_phone_plan(claim.call.plan, options),
           {:ok, runtime} <- CallEngineOptions.build(options, claim.call),
           do:
             CallEngine.start_call(
               claim.call.plan,
               Keyword.put(runtime, :call_admission, {self(), token})
             )

    case result do
      {:ok, room} -> admit_prepared_call(options, claim, room, token)
      {:error, _reason} -> {:error, :room_start_failed}
    end
  end

  defp admit_prepared_call(options, claim, room, token) do
    with {:ok, :admit, bound} <- Cleanup.bind(claim, room.incarnation_id, options),
         {:ok, started} <- mark_started(options, bound, room.incarnation_id, DateTime.utc_now()),
         :ok <-
           CallEngine.admit_call(
             claim.call.tenant_key,
             claim.call.room_id,
             room.incarnation_id,
             token
           ) do
      case CallEngine.participant_snapshot(
             claim.call.tenant_key,
             claim.call.room_id,
             claim.participant_id
           ) do
        {:ok, participant} -> {:ok, room, participant, started}
        {:error, _reason} -> {:started, room, started}
      end
    else
      {:ok, :cancel, _bound} ->
        cancel_prepared_call(claim, room, token, :call_admission_cancelled)

      {:error, reason} ->
        cancel_prepared_call(claim, room, token, reason)
    end
  rescue
    exception ->
      cancel_prepared_call(claim, room, token, :admission_failed)
      reraise exception, __STACKTRACE__
  catch
    kind, reason ->
      cancel_prepared_call(claim, room, token, :admission_failed)
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp cancel_prepared_call(claim, room, token, reason) do
    _cleanup =
      CallEngine.cancel_call_admission(
        claim.call.tenant_key,
        claim.call.room_id,
        room.incarnation_id,
        token
      )

    {:admission_error, reason}
  end

  defp matching_incoming_service(service, claim) do
    reference = service.identity.service_reference

    case Map.get(claim.call.plan.participants, claim.participant_ref) do
      %{telephony_service: ^reference} when not is_nil(reference) ->
        if TelephonyAdmissionClaim.valid_service?(claim) and
             service.identity.scope == {:tenant, claim.call.tenant_key} and
             service.identity.service_id == claim.service and
             service.identity.provider == claim.provider and
             service.identity.provider_connection_id == claim.provider_connection_id,
           do: :ok,
           else: {:error, :telephony_service_mismatch}

      _unbound ->
        {:error, :telephony_service_mismatch}
    end
  end

  defp validate_phone_plan(plan, options) do
    repository_options =
      case Keyword.get(options, :service_registry) do
        %ServiceRegistry{} = registry -> Keyword.merge(options, registry.repository_options)
        _missing -> options
      end

    TelephonyPlanBindings.with_active(plan, repository_options, fn -> :ok end)
  end

  defp join_running_participant(%PreparedCall{} = call, participant) do
    with %DateTime{} <- call.started_at,
         incarnation_id when is_binary(incarnation_id) and byte_size(incarnation_id) > 0 <-
           call.incarnation_id,
         {:ok, command} <-
           JoinParticipant.new(
             tenant_id: call.tenant_key,
             actor_id: call.plan.actor_id,
             room_id: call.room_id,
             participant_id: participant.participant_id,
             role: participant.kind,
             deadline: DateTime.add(DateTime.utc_now(), @command_timeout_seconds, :second)
           ),
         {:ok, participant_snapshot} <- CallEngine.join_participant(command, incarnation_id) do
      {:joined, participant_snapshot}
    else
      _unavailable -> {:join_error, :participant_start_failed}
    end
  end

  defp transfer_destination?(%{
         kind: :human,
         connection: %{service: :web, mode: :receive, admission: :transfer}
       }),
       do: true

  defp transfer_destination?(_participant), do: false

  defp ttl_options(options, nil), do: options

  defp ttl_options(options, ttl_seconds) do
    Keyword.put(options, :join_token_ttl_seconds, ttl_seconds)
  end

  defp telephony_activation_options(options) do
    activation_options =
      Keyword.take(options, [:media_admission, :telephony_usage_clock, :telephony_usage_reporter])
      |> rename_option(:telephony_usage_clock, :usage_clock)
      |> rename_option(:telephony_usage_reporter, :usage_reporter)

    case Keyword.fetch(options, :telephony_leg_id) do
      {:ok, generator} -> Keyword.put(activation_options, :leg_id, generator)
      :error -> activation_options
    end
  end

  defp rename_option(options, source, destination) do
    case Keyword.pop(options, source) do
      {nil, options} -> options
      {value, options} -> Keyword.put(options, destination, value)
    end
  end
end
