defmodule Vxpipe.Gateway.TelephonyHarnessBackend do
  @moduledoc false

  use Agent

  @behaviour Vxpipe.Gateway.Telephony.CallIngressBackend

  alias Vxpipe.CallEngine.Room.Snapshot, as: RoomSnapshot
  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.Calls.TelephonyAdmissionClaim
  alias Vxpipe.Gateway.CallAdmission

  alias Vxpipe.Gateway.Telephony.{
    IncomingLegActivationResult,
    ConfiguredService,
    IngressIdentity,
    MediaBinding
  }

  def start_link(options) do
    Agent.start_link(fn ->
      %{
        available?: true,
        answer_observer: nil,
        journal_observer: nil,
        claim: Keyword.fetch!(options, :claim),
        claimed?: false,
        operations: [],
        runtime_options: Keyword.fetch!(options, :runtime_options)
      }
    end)
  end

  def hold_next_journal_write(agent, observer),
    do: Agent.update(agent, &%{&1 | journal_observer: observer})

  def block_answer(agent, observer), do: Agent.update(agent, &%{&1 | answer_observer: observer})
  def claim(agent), do: Agent.get(agent, & &1.claim)

  def backend(agent), do: {__MODULE__, agent}

  def available?(agent), do: Agent.get(agent, & &1.available?)

  def operations(agent) do
    Agent.get(agent, &Enum.reverse(&1.operations))
  end

  def make_storage_unavailable(agent) do
    Agent.update(agent, &%{&1 | available?: false})
  end

  @impl true
  def claim_incoming(agent, %IngressIdentity{} = identity, %Event{} = event) do
    Agent.get_and_update(agent, fn state ->
      state = record(state, {:claim_incoming, event.provider_event_id})

      state =
        if event.connection_type == "sip" and not state.claimed?,
          do: put_in(state.claim.remote_attempt_id, event.remote_attempt_id),
          else: state

      cond do
        not state.available? ->
          {{:error, :repository_unavailable}, state}

        not matches_claim?(state.claim, identity, event) ->
          {{:error, :route_unavailable}, state}

        state.claimed? ->
          {{:duplicate, state.claim}, state}

        true ->
          {{:ok, state.claim}, %{state | claimed?: true}}
      end
    end)
  end

  @impl true
  def start_incoming(agent, %TelephonyAdmissionClaim{} = claim, %ConfiguredService{} = service) do
    runtime_options = operation(agent, {:start_incoming, claim.call.id})
    CallAdmission.start_incoming(runtime_options, claim, service)
  end

  @impl true
  def start_incoming(agent, claim, service, owner, token) do
    options = operation(agent, {:start_incoming, claim.call.id})
    CallAdmission.start_incoming(options, claim, service, owner, token)
  end

  @impl true
  def bind_incoming(agent, claim, incarnation) do
    options = Agent.get(agent, & &1.runtime_options)

    if Keyword.get(options, :managed_cleanup, false) do
      CallAdmission.bind_incoming(options, claim, incarnation)
    else
      bind_legacy(agent, claim, incarnation)
    end
  end

  defp bind_legacy(agent, claim, incarnation) do
    Agent.get_and_update(agent, fn state ->
      if state.available? do
        claim = %{claim | call: %{claim.call | incarnation_id: incarnation}}
        {{:ok, :admit, claim}, %{state | claim: claim}}
      else
        {{:error, :repository_unavailable}, state}
      end
    end)
  end

  @impl true
  def identify_incoming(agent, service, claim, room, leg) do
    CallAdmission.identify_incoming(
      Agent.get(agent, & &1.runtime_options),
      service,
      claim,
      room,
      leg
    )
  end

  @impl true
  def prepare_incoming(agent, identity) do
    options =
      operation(agent, {:activate_incoming, identity.binding.call_id, identity.binding.leg})

    CallAdmission.prepare_incoming(options, identity)
  end

  @impl true
  def submit_incoming(agent, prepared) do
    decision =
      if observer = Agent.get(agent, & &1.answer_observer) do
        send(observer, {:incoming_answer_pending, self()})

        receive do
          :release_incoming_answer -> :ok
          :reject_incoming_answer -> {:error, :command_rejected}
        end
      else
        :ok
      end

    with :ok <- decision do
      CallAdmission.submit_incoming(Agent.get(agent, & &1.runtime_options), prepared)
    end
  end

  @impl true
  def release_incoming(agent, claim, token),
    do: CallAdmission.release_incoming(Agent.get(agent, & &1.runtime_options), claim, token)

  @impl true
  def cancel_incoming(agent, claim, token, reason),
    do:
      CallAdmission.cancel_incoming(Agent.get(agent, & &1.runtime_options), claim, token, reason)

  @impl true
  def end_incoming(agent, service, event, activation, reason),
    do:
      CallAdmission.end_incoming(
        Agent.get(agent, & &1.runtime_options),
        service,
        event,
        activation,
        reason
      )

  @impl true
  def activate_incoming(
        agent,
        %ConfiguredService{} = service,
        %TelephonyAdmissionClaim{} = claim,
        %RoomSnapshot{} = room,
        leg
      ) do
    runtime_options = operation(agent, {:activate_incoming, claim.call.id, leg})
    CallAdmission.activate_incoming(runtime_options, service, claim, room, leg)
  end

  @impl true
  def mark_incoming_started(agent, claim, incarnation_id, started_at) do
    Agent.get_and_update(agent, fn state ->
      state = record(state, {:mark_incoming_started, incarnation_id, started_at})

      if state.available? do
        call = %{
          claim.call
          | state: :running,
            incarnation_id: incarnation_id,
            started_at: started_at
        }

        started = %{claim | call: call}
        {{:ok, started}, %{state | claim: started}}
      else
        {{:error, :repository_unavailable}, state}
      end
    end)
  end

  @impl true
  def mark_incoming_failed(agent, claim, reason) do
    Agent.get_and_update(agent, fn state ->
      state = record(state, {:mark_incoming_failed, reason})

      if state.available? do
        failed = %{claim | call: %{claim.call | state: :failed, terminal_reason: reason}}
        {{:ok, failed}, %{state | claim: failed}}
      else
        {{:error, :repository_unavailable}, state}
      end
    end)
  end

  @impl true
  def handle_live_event(
        agent,
        %TelephonyAdmissionClaim{} = claim,
        %IncomingLegActivationResult{binding: %MediaBinding{}} = activation,
        source,
        %Event{} = event
      ) do
    runtime_options = operation(agent, {:handle_live_event, event.kind})

    CallAdmission.handle_live_event(
      runtime_options,
      claim,
      activation,
      source,
      event
    )
  end

  @impl true
  def record_caller_recovery(agent, claim, {:timed, entry, _elapsed_ms}, command_id, deadline),
    do: record_caller_recovery(agent, claim, entry, command_id, deadline)

  def record_caller_recovery(agent, claim, {phase, reason}, command_id, deadline) do
    operation(agent, {:caller_recovery_reason, reason, command_id})
    record_caller_recovery(agent, claim, phase, command_id, deadline)
  end

  def record_caller_recovery(agent, _claim, phase, command_id, _deadline) do
    operation(agent, {:caller_recovery, phase, command_id})

    if observer =
         Agent.get_and_update(agent, fn state ->
           {state.journal_observer, %{state | journal_observer: nil}}
         end) do
      send(observer, {:journal_write_in_flight, self(), phase})

      receive do
        :finish_write -> :ok
      end
    end

    if available?(agent), do: :ok, else: {:error, :storage_unavailable}
  end

  defp operation(agent, value) do
    Agent.get_and_update(agent, fn state ->
      {state.runtime_options, record(state, value)}
    end)
  end

  defp record(state, value), do: %{state | operations: [value | state.operations]}

  defp matches_claim?(claim, identity, event) do
    identity.scope == {:tenant, claim.call.tenant_key} and
      identity.service_id == claim.service and
      identity.provider == claim.provider and
      identity.provider_connection_id == claim.provider_connection_id and
      event.provider == claim.provider and
      event.provider_event_id == claim.provider_event_id and
      event.provider_connection_id == claim.provider_connection_id and
      event.provider_call_control_id == claim.provider_call_control_id and
      event.provider_call_leg_id == claim.provider_call_leg_id and
      event.provider_call_session_id == claim.provider_call_session_id
  end
end
