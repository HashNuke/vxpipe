defmodule Vxpipe.CallEngine.RoomAuthority.Entry do
  @moduledoc "Owns the internal participant run from opening startup through input release."

  use GenServer

  alias Vxpipe.CallEngine.{EntryHandoff, Id, RoomParticipantSupervisor}
  alias Vxpipe.CallEngine.Archive.Recorder
  alias Vxpipe.CallEngine.Participant.Snapshot
  alias Vxpipe.CallEngine.ResolvedCallPlan.Participant
  alias Vxpipe.CallEngine.RoomAuthority.{ParticipantTransfer, Startup, StartupReadiness}
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  @enforce_keys [:binding, :monitor]
  defstruct @enforce_keys
  @type t :: %__MODULE__{binding: {Participant.t(), String.t(), pid()}, monitor: reference()}

  def start_link({participant_id, activation_id}) do
    GenServer.start_link(__MODULE__, {participant_id, activation_id}, name: via(activation_id))
  end

  @impl true
  def init(identity), do: {:ok, identity}

  def start(plan, state) do
    if plan.opening_audio || Map.fetch!(plan.participants, plan.entry_receiver).kind == :agent do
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
         pid when is_pid(pid) <- GenServer.whereis(via(activation)) do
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

  def handoff(state, target) do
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
        reason: :opening_completed
      }
    }

    case ParticipantTransfer.begin(request, nil, state) do
      {:noreply, state} ->
        {:ok, %{state | startup: %{state.startup | status: :handing_off}}}

      {:reply, {:error, _reason}, state} ->
        StartupReadiness.failed(state, :entry_start_failed)
        {:ok, state}
    end
  end

  def finish(%{entry_run: nil} = state), do: state

  def finish(state) do
    %{binding: {entry, _, _}} = state.entry_run
    id = entry.participant_id
    supervisor = Map.fetch!(state.participant_supervisors, id)
    :ok = RoomParticipantSupervisor.stop_participant(state.snapshot.incarnation_id, supervisor)
    release(state)
  end

  def release(state) do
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
