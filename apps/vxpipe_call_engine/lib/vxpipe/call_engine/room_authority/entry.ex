defmodule Vxpipe.CallEngine.RoomAuthority.Entry do
  @moduledoc "Owns the internal participant run from opening startup through input release."

  use GenServer

  alias Vxpipe.CallEngine.MediaPolicy.Authority
  alias Vxpipe.CallEngine.{CallLifecycle, EntryHandoff, Id, RoomParticipantSupervisor}
  alias Vxpipe.CallEngine.Archive.Recorder
  alias Vxpipe.CallEngine.Participant.Snapshot
  alias Vxpipe.CallEngine.ResolvedCallPlan.Participant

  alias Vxpipe.CallEngine.RoomAuthority.{
    EndCall,
    FirstMessage,
    ParticipantLifecycle,
    ParticipantTransfer,
    Startup,
    StartupReadiness
  }

  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  @enforce_keys [:binding, :monitor]
  defstruct @enforce_keys ++ [timer: nil]

  @type t :: %__MODULE__{
          binding: {Participant.t(), String.t(), pid()},
          monitor: reference(),
          timer: reference() | nil
        }

  def start_link({participant_id, activation_id}) do
    GenServer.start_link(__MODULE__, {participant_id, activation_id}, name: via(activation_id))
  end

  @impl true
  def init(identity), do: {:ok, identity}

  def start(plan, state) do
    entry = Map.fetch!(plan.participants, "__entry__")

    if entry.opening || entry.keypad_actions != [] ||
         Map.fetch!(plan.participants, plan.entry_receiver).kind == :agent do
      start_run(plan, state)
    else
      {:ok, state}
    end
  end

  defp start_run(plan, state) do
    entry = Map.fetch!(plan.participants, "__entry__")
    id = entry.participant_id
    activation = Id.generate(:activation)

    snapshot = %Snapshot{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: state.snapshot.incarnation_id,
      participant_id: id,
      role: :entry,
      state: :joined,
      created_by_actor_id: plan.actor_id,
      created_by_command_id: Id.generate(:command)
    }

    with {:ok, supervisor, ^snapshot} <-
           RoomParticipantSupervisor.start_entry(snapshot, activation),
         pid when is_pid(pid) <- GenServer.whereis(via(activation)),
         {:ok, _snapshot} <- Authority.admit(state.media_policy_authority, id) do
      recorder =
        state.archive_recorder
        |> Recorder.bind_participant_activation(id, activation)
        |> Recorder.participant_joined(snapshot)

      {:ok,
       %{
         state
         | entry_run: %__MODULE__{
             binding: {entry, activation, pid},
             monitor: Process.monitor(supervisor)
           },
           participant_supervisors: Map.put(state.participant_supervisors, id, supervisor),
           archive_recorder: recorder
       }}
    else
      _unavailable -> {:error, :entry_start_failed}
    end
  end

  def startup_prepared(%{entry_run: %{binding: {entry, activation, _}, timer: nil}} = state)
      when entry.keypad_actions != [] do
    with {:ok, deadline} <-
           CallLifecycle.allow_key_wait(state.call_lifecycle, entry.wait_for_key_ms) do
      timer =
        Process.send_after(self(), {:entry_key_wait_elapsed, activation}, entry.wait_for_key_ms)

      {:ok,
       %{
         state
         | entry_run: %{state.entry_run | timer: timer},
           startup: %{state.startup | deadline_ms: deadline, status: :waiting_for_key}
       }}
    else
      # A terminal lifecycle notification is already en route.
      {:error, :unavailable} -> {:ok, state}
    end
  end

  def startup_prepared(%{entry_run: %{timer: timer}} = state) when is_reference(timer),
    do: {:ok, state}

  def startup_prepared(state), do: handoff(state, :opening_completed)

  def elapsed(activation, %{entry_run: %{binding: {entry, activation, _}, timer: timer}} = state)
      when is_reference(timer) do
    state = %{state | entry_run: %{state.entry_run | timer: nil}}

    case entry.on_no_key do
      :hangup -> EndCall.no_key_pressed(state)
      :handoff -> StartupReadiness.reply(handoff(state, :key_wait_elapsed), state)
    end
  end

  def elapsed(_activation, state), do: {:noreply, state}

  def transfer_started(%{entry_run: %__MODULE__{}} = state) do
    state = state |> cancel_wait() |> StartupReadiness.discard_setup()
    state = %{state | startup: %{state.startup | status: :handing_off}}
    plan = state.participant_transfer_runtime.plan
    fallback = Map.fetch!(plan.participants, plan.entry_receiver)

    # A mapped transfer replaces the directly bound human as well as Entry.
    if fallback.kind == :human do
      ParticipantLifecycle.retire(fallback.participant_id, state)
    else
      state
    end
  end

  def transfer_started(state), do: state

  defp cancel_wait(%{entry_run: %{timer: timer}} = state) when is_reference(timer) do
    Process.cancel_timer(timer)
    %{state | entry_run: %{state.entry_run | timer: nil}}
  end

  defp cancel_wait(state), do: state

  defp handoff(state, reason) do
    plan = state.participant_transfer_runtime.plan

    case Map.fetch!(plan.participants, plan.entry_receiver) do
      %{kind: :agent} = receiver ->
        transfer(state, receiver, reason)

      %{kind: :human, participant_id: id} ->
        if MapSet.member?(state.participant_ids, id) do
          direct_handoff(state)
        else
          StartupReadiness.failed(state, :entry_start_failed)
          {:ok, state}
        end
    end
  end

  defp direct_handoff(%{entry_run: nil} = state),
    do: state |> StartupReadiness.release() |> FirstMessage.start()

  defp direct_handoff(state) do
    state = finish(state)
    # Leaving Entry changes media policy. Rebuild the human's routes and recording tracks.
    startup = %{state.startup | resources_ready?: false, ready_graph: nil, status: :prepared}
    StartupReadiness.ready(%{state | startup: startup})
  end

  defp transfer(state, target, reason) do
    plan = state.participant_transfer_runtime.plan
    {entry, activation, capability} = state.entry_run.binding
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    connection_id =
      Enum.find_value(state.connections, fn {id, connection} ->
        if connection.participant_id == caller.participant_id and connection.admission == :main,
          do: id
      end)

    request = %Request{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: state.snapshot.incarnation_id,
      source_flow_key: entry.flow_key,
      source_participant_id: entry.participant_id,
      source_activation_id: activation,
      source_capability: capability,
      caller_participant_id: caller.participant_id,
      connection_id: connection_id,
      command_id: Id.generate(:command),
      correlation_id: Id.generate(:turn),
      tool_call_id: nil,
      destination_flow_key: target.flow_key,
      destination_participant_id: target.participant_id,
      request_origin: :entry,
      reason: nil,
      trigger: %EntryHandoff{
        activation_id: activation,
        reason: reason
      }
    }

    case ParticipantTransfer.begin(request, nil, state) do
      {:noreply, state} ->
        {:ok, transfer_started(state)}

      {:reply, {:error, _reason}, state} ->
        StartupReadiness.failed(state, :entry_start_failed)
        {:ok, state}
    end
  end

  defp finish(state) do
    %{binding: {entry, _, _}} = state.entry_run
    id = entry.participant_id
    {:ok, _snapshot} = Authority.leave(state.media_policy_authority, id)
    supervisor = Map.fetch!(state.participant_supervisors, id)
    :ok = RoomParticipantSupervisor.stop_participant(state.snapshot.incarnation_id, supervisor)
    release(state)
  end

  def release(state) do
    state = cancel_wait(state)
    %{binding: {entry, _, _}, monitor: monitor} = state.entry_run
    id = entry.participant_id
    :ok = Startup.discard_text_to_speech(state.opening_audio.capability, state)
    Process.demonitor(monitor, [:flush])

    %{
      state
      | entry_run: nil,
        opening_audio: %{state.opening_audio | capability: nil},
        committed_departures: MapSet.delete(state.committed_departures, id),
        participant_supervisors: Map.delete(state.participant_supervisors, id),
        archive_recorder: Recorder.participant_left(state.archive_recorder, id, :normal)
    }
  end

  defp via(activation),
    do: {:via, Registry, {Vxpipe.CallEngine.RoomRegistry, {:entry_run, activation}}}
end
