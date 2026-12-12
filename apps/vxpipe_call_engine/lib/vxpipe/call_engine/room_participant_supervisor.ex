defmodule Vxpipe.CallEngine.RoomParticipantSupervisor do
  @moduledoc false

  use DynamicSupervisor

  alias Vxpipe.CallEngine.Command.JoinParticipant
  alias Vxpipe.CallEngine.Participant.Snapshot
  alias Vxpipe.CallEngine.ParticipantSupervisor
  alias Vxpipe.CallEngine.ProcessNames

  def start_link(options) do
    incarnation_id = Keyword.fetch!(options, :incarnation_id)
    DynamicSupervisor.start_link(__MODULE__, :ok, name: via(incarnation_id))
  end

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :incarnation_id)},
      start: {__MODULE__, :start_link, [options]},
      type: :supervisor
    }
  end

  @impl true
  def init(:ok), do: DynamicSupervisor.init(strategy: :one_for_one)

  def start_participant(incarnation_id, %JoinParticipant{} = command, options \\ []) do
    start_snapshot(Snapshot.from_join(command, incarnation_id), options)
  end

  def start_entry(%Snapshot{role: :entry} = snapshot, activation_id) do
    start_snapshot(snapshot, entry_run: {snapshot.participant_id, activation_id})
  end

  defp start_snapshot(snapshot, options) do
    generation = Keyword.get_lazy(options, :generation, &ParticipantSupervisor.new_generation/0)

    participant_options =
      options
      |> Keyword.take([:agent_activation, :entry_run])
      |> Keyword.put(:snapshot, snapshot)
      |> Keyword.put(:generation, generation)

    case DynamicSupervisor.start_child(
           via(snapshot.incarnation_id),
           {ParticipantSupervisor, participant_options}
         ) do
      {:ok, _pid} ->
        {:ok, ParticipantSupervisor.ref(snapshot, generation), snapshot}

      {:error, {:already_started, _pid}} ->
        {:error, :participant_already_exists}

      {:error, {:shutdown, {:failed_to_start_child, _child, {:already_started, _pid}}}} ->
        {:error, :participant_already_exists}

      {:error, reason} ->
        if already_started?(reason),
          do: {:error, :participant_already_exists},
          else: {:error, reason}
    end
  end

  @doc """
  Stops the exact participant generation named by `participant`. A missing
  holder means that generation has already gone, so the stop succeeds without
  touching any later holder of the same participant ID.
  """
  def stop_participant(incarnation_id, participant) do
    case GenServer.whereis(participant) do
      nil ->
        :ok

      pid ->
        # Children can report DOWN while the participant is still shutting down.
        # Mark this exact generation until the synchronous termination has finished.
        key = retiring_key(participant)
        _ = ProcessNames.register(key, nil)

        try do
          case DynamicSupervisor.terminate_child(via(incarnation_id), pid) do
            {:error, :not_found} -> :ok
            result -> result
          end
        after
          ProcessNames.unregister(key)
        end
    end
  end

  def retiring?(participant) do
    ProcessNames.whereis(retiring_key(participant)) != nil or
      GenServer.whereis(participant) == nil
  end

  defp retiring_key(participant), do: {:retiring_participant, ProcessNames.key(participant)}

  defp already_started?({:already_started, pid}) when is_pid(pid), do: true

  defp already_started?(value) when is_tuple(value) do
    value
    |> Tuple.to_list()
    |> Enum.any?(&already_started?/1)
  end

  defp already_started?(_value), do: false

  defp via(incarnation_id) do
    Vxpipe.CallEngine.ProcessNames.name({:participant_supervisor, incarnation_id})
  end
end
