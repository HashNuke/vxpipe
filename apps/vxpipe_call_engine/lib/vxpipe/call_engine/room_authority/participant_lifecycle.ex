defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantLifecycle do
  @moduledoc false

  alias Vxpipe.CallEngine.Archive.Recorder, as: ArchiveRecorder
  alias Vxpipe.CallEngine.MediaPolicy.Authority, as: MediaPolicyAuthority

  alias Vxpipe.CallEngine.{
    Error,
    ParticipantSupervisor,
    RoomCapabilitySupervisor,
    RoomParticipantSupervisor
  }

  alias Vxpipe.CallEngine.RoomAuthority.{
    AgentOutput,
    ConnectionLifecycle,
    ParticipantPreparation,
    State,
    TextCapability
  }

  @spec join(struct(), State.t()) :: {:reply, {:ok, struct()} | {:error, Error.t()}, State.t()}
  @spec join(struct(), State.t(), String.t() | nil) ::
          {:reply, {:ok, struct()} | {:error, Error.t()}, State.t()}
  def join(command, state, expected_incarnation \\ nil)

  def join(_command, %State{} = state, expected_incarnation)
      when not is_nil(expected_incarnation) and
             expected_incarnation != state.snapshot.incarnation_id do
    error = Error.new(:room_incarnation_changed, "The room incarnation has changed.")
    {:reply, {:error, error}, state}
  end

  def join(command, %State{} = state, _expected_incarnation) do
    if MapSet.member?(state.participant_ids, command.participant_id) do
      {:reply, {:error, already_exists(command.participant_id)}, state}
    else
      admit(command, state)
    end
  end

  @spec start(struct(), State.t(), keyword()) ::
          {:ok, struct(), State.t()} | {:error, term()}
  def start(command, %State{} = state, options \\ []) do
    case prepare(command, state, options) do
      {:ok, preparation} ->
        case commit(preparation, state) do
          {:ok, _participant, _state} = started ->
            started

          {:error, _reason} = error ->
            _ = discard(preparation, state)
            error
        end

      {:error, _reason} = error ->
        error
    end
  end

  @spec prepare(struct(), State.t(), keyword()) ::
          {:ok, ParticipantPreparation.t()} | {:error, term()}
  def prepare(command, state_or_incarnation_id, options \\ [])

  def prepare(command, %State{} = state, options) do
    prepare(command, state.snapshot.incarnation_id, options)
  end

  @spec prepare(struct(), String.t(), keyword()) ::
          {:ok, ParticipantPreparation.t()} | {:error, term()}
  def prepare(command, incarnation_id, options)
      when is_binary(incarnation_id) and is_list(options) do
    case RoomParticipantSupervisor.start_participant(
           incarnation_id,
           command,
           options
         ) do
      {:ok, participant_supervisor, participant} ->
        {:ok,
         %ParticipantPreparation{
           participant_supervisor: participant_supervisor,
           snapshot: participant,
           activation_id: activation_id(options)
         }}

      error ->
        error
    end
  end

  @spec commit(ParticipantPreparation.t(), State.t()) ::
          {:ok, struct(), State.t()}
          | {:error, :media_policy_unavailable | :participant_unavailable}
  def commit(preparation, state, policy \\ :admit)

  def commit(%ParticipantPreparation{} = preparation, %State{} = state, policy) do
    participant = preparation.snapshot
    participant_supervisor = preparation.participant_supervisor
    monitor = Process.monitor(participant_supervisor)

    with true <-
           ParticipantSupervisor.registered?(
             participant.tenant_id,
             participant.room_id,
             participant.participant_id,
             participant_supervisor
           ),
         :ok <-
           commit_media_policy(state.media_policy_authority, participant.participant_id, policy) do
      commit_available(preparation, participant, monitor, state)
    else
      false ->
        Process.demonitor(monitor, [:flush])
        {:error, :participant_unavailable}

      {:error, :media_policy_unavailable} = error ->
        Process.demonitor(monitor, [:flush])
        error
    end
  end

  defp commit_available(preparation, participant, monitor, state) do
    participant_supervisor = preparation.participant_supervisor

    state = %{
      state
      | activated_agent_participant_ids:
          remember_agent_activation(state.activated_agent_participant_ids, participant),
        participant_monitors:
          Map.put(state.participant_monitors, monitor, participant.participant_id),
        participant_supervisors:
          Map.put(
            state.participant_supervisors,
            participant.participant_id,
            participant_supervisor
          ),
        participant_ids: MapSet.put(state.participant_ids, participant.participant_id),
        participant_roles:
          Map.put(state.participant_roles, participant.participant_id, participant.role)
    }

    archive_recorder =
      state.archive_recorder
      |> ArchiveRecorder.bind_participant_activation(
        participant.participant_id,
        preparation.activation_id
      )
      |> ArchiveRecorder.participant_joined(participant)

    {:ok, participant, %{state | archive_recorder: archive_recorder}}
  end

  @spec discard(ParticipantPreparation.t(), State.t()) :: :ok | {:error, term()}
  def discard(%ParticipantPreparation{} = preparation, %State{} = state) do
    discard(preparation, state.snapshot.incarnation_id)
  end

  @spec discard(ParticipantPreparation.t(), String.t()) :: :ok | {:error, term()}
  def discard(%ParticipantPreparation{} = preparation, incarnation_id)
      when is_binary(incarnation_id) do
    RoomParticipantSupervisor.stop_participant(
      incarnation_id,
      preparation.participant_supervisor
    )
  end

  def retire(participant_id, state) do
    state =
      case Enum.find(state.participant_monitors, fn {_ref, id} -> id == participant_id end) do
        {monitor, ^participant_id} ->
          Process.demonitor(monitor, [:flush])
          supervisor = Map.fetch!(state.participant_supervisors, participant_id)
          state = remove(monitor, :participant_unavailable, state)

          :ok =
            RoomParticipantSupervisor.stop_participant(state.snapshot.incarnation_id, supervisor)

          state

        nil ->
          state
      end

    state = ConnectionLifecycle.remove_participant(participant_id, state)
    %{state | held_participant_ids: MapSet.delete(state.held_participant_ids, participant_id)}
  end

  @spec remove(reference(), term(), State.t()) :: State.t()
  def remove(monitor, reason, %State{} = state) do
    {participant_id, participant_monitors} = Map.pop(state.participant_monitors, monitor)

    if MapSet.member?(state.committed_departures, participant_id) do
      snapshot = MediaPolicyAuthority.snapshot(state.media_policy_authority)

      if MapSet.member?(snapshot.present_participant_ids, participant_id),
        do: exit(:committed_departure_changed)
    else
      :ok = leave_media_policy(state.media_policy_authority, participant_id)
    end

    affected_connections =
      Map.filter(state.connections, fn {_connection_id, connection} ->
        connection.participant_id == participant_id
      end)

    state = AgentOutput.retire_source(state, participant_id)
    notify_connections(affected_connections, :participant_unavailable)

    if state.text_capability != nil and
         state.text_capability.participant_id == participant_id do
      notify_connections(state.connections, :agent_unavailable)
      TextCapability.stop(state)
    end

    if state.text_to_speech_capability != nil and
         state.text_to_speech_capability.participant_id == participant_id do
      _ =
        RoomCapabilitySupervisor.stop_capability(
          state.snapshot.incarnation_id,
          state.text_to_speech_capability.pid
        )
    end

    state = %{
      state
      | participant_monitors: participant_monitors,
        committed_departures: MapSet.delete(state.committed_departures, participant_id),
        participant_supervisors: Map.delete(state.participant_supervisors, participant_id),
        participant_ids: MapSet.delete(state.participant_ids, participant_id),
        participant_roles: Map.delete(state.participant_roles, participant_id)
    }

    archive_recorder =
      ArchiveRecorder.participant_left(state.archive_recorder, participant_id, reason)

    %{state | archive_recorder: archive_recorder}
  end

  defp admit(command, state) do
    case start(command, state) do
      {:ok, participant, state} ->
        {:reply, {:ok, participant}, state}

      {:error, :participant_already_exists} ->
        {:reply, {:error, already_exists(command.participant_id)}, state}

      {:error, _reason} ->
        {:reply,
         {:error,
          Error.new(
            :room_start_failed,
            "The participant could not be admitted.",
            retryable: true
          )}, state}
    end
  end

  defp notify_connections(connections, reason) do
    Enum.each(connections, fn {_connection_id, connection} ->
      send(connection.pid, {:vxpipe_connection_unavailable, reason})
    end)
  end

  defp remember_agent_activation(participant_ids, %{role: :agent, participant_id: participant_id}) do
    MapSet.put(participant_ids, participant_id)
  end

  defp remember_agent_activation(participant_ids, _participant), do: participant_ids

  defp activation_id(options) do
    case Keyword.get(options, :agent_activation) do
      activation when is_list(activation) -> Keyword.get(activation, :activation_id)
      _none -> nil
    end
  end

  defp already_exists(participant_id) do
    Error.new(
      :participant_already_exists,
      "The participant already exists.",
      details: %{"participant_id" => participant_id}
    )
  end

  defp commit_media_policy(authority, participant, :admit),
    do: admit_media_policy(authority, participant)

  defp commit_media_policy(authority, participant, {:prepared, candidate}) do
    if MediaPolicyAuthority.snapshot(authority) == candidate.snapshot and
         MapSet.member?(candidate.snapshot.present_participant_ids, participant),
       do: :ok,
       else: {:error, :media_policy_unavailable}
  end

  defp admit_media_policy(nil, _participant_id), do: :ok

  defp admit_media_policy(authority, participant_id) do
    case MediaPolicyAuthority.admit(authority, participant_id) do
      {:ok, _snapshot} -> :ok
      {:error, _reason} -> {:error, :media_policy_unavailable}
    end
  catch
    :exit, _reason -> {:error, :media_policy_unavailable}
  end

  defp leave_media_policy(nil, _participant_id), do: :ok

  defp leave_media_policy(authority, participant_id) do
    result =
      try do
        MediaPolicyAuthority.leave(authority, participant_id)
      catch
        :exit, _reason -> {:error, :unavailable}
      end

    case result do
      {:ok, _snapshot} -> :ok
      {:error, reason} -> exit({:media_policy_transition_failed, reason})
    end
  end
end
