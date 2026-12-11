defmodule Vxpipe.CallEngine.RoomAuthority.Entry do
  @moduledoc "Owns the internal participant run from opening startup through input release."

  use GenServer

  alias Vxpipe.CallEngine.{Id, RoomParticipantSupervisor}
  alias Vxpipe.CallEngine.Archive.Recorder
  alias Vxpipe.CallEngine.Participant.Snapshot
  alias Vxpipe.CallEngine.ResolvedCallPlan.Participant
  alias Vxpipe.CallEngine.RoomAuthority.Startup

  @enforce_keys [:binding, :monitor]
  defstruct @enforce_keys
  @type t :: %__MODULE__{binding: {Participant.t(), String.t(), pid()}, monitor: reference()}

  def start_link({participant_id, activation_id}) do
    GenServer.start_link(__MODULE__, {participant_id, activation_id}, name: via(activation_id))
  end

  @impl true
  def init(identity), do: {:ok, identity}

  def start(%{opening_audio: nil}, state), do: {:ok, state}

  def start(plan, state) do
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

  def finish(%{entry_run: nil} = state), do: state

  def finish(state) do
    %{binding: {entry, _, _}, monitor: monitor} = state.entry_run
    id = entry.participant_id
    {supervisor, supervisors} = Map.pop!(state.participant_supervisors, id)
    :ok = Startup.discard_text_to_speech(state.opening_audio.capability, state)
    :ok = RoomParticipantSupervisor.stop_participant(state.snapshot.incarnation_id, supervisor)
    Process.demonitor(monitor, [:flush])

    %{
      state
      | entry_run: nil,
        opening_audio: %{state.opening_audio | capability: nil},
        participant_supervisors: supervisors,
        archive_recorder: Recorder.participant_left(state.archive_recorder, id, :normal)
    }
  end

  defp via(activation),
    do: {:via, Registry, {Vxpipe.CallEngine.RoomRegistry, {:entry_run, activation}}}
end
