defmodule Vxpipe.CallEngine.RoomAuthority.ConnectionLifecycle do
  @moduledoc false

  alias Vxpipe.CallEngine.Archive.Recorder, as: ArchiveRecorder
  alias Vxpipe.CallEngine.Media.Ingress
  alias Vxpipe.CallEngine.MediaPolicy.Authority, as: MediaPolicyAuthority

  alias Vxpipe.CallEngine.{
    ConnectionSpeechPreparation,
    Error,
    ParticipantCapabilitySupervisor,
    RoomParticipantSupervisor
  }

  alias Vxpipe.CallEngine.RoomAuthority.{
    DataWait,
    Entry,
    OutputHistory,
    RecordingBinding,
    SpeechToSpeech,
    STTAudioAdmission,
    StartupReadiness,
    State,
    TextCapability,
    TurnState,
    VariableUpdates
  }

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Phase
  alias Vxpipe.CallEngine.RoomAuthority.STSSourceCutover

  @spec attach(struct(), pid(), pid(), pid() | nil, reference(), boolean(), State.t()) ::
          {:reply, {:ok, atom(), term()} | {:error, Error.t()}, State.t()}
  def current_source_ingress?(state, ingress, identity) do
    connection = Map.get(state.connections, Map.get(identity, :connection_id))

    is_map(connection) and Map.get(connection, :source_control?, false) and
      Map.get(connection, :participant_id) == Map.get(identity, :participant_id) and
      Map.get(connection, :speech_to_text) != nil and
      Map.get(connection.speech_to_text, :ingress) == ingress and
      state.snapshot.tenant_id == Map.get(identity, :tenant_id) and
      state.snapshot.room_id == Map.get(identity, :room_id) and
      state.snapshot.incarnation_id == Map.get(identity, :incarnation_id)
  end

  def attach(
        command,
        caller,
        subscriber,
        output_sink,
        room_monitor,
        source_control?,
        %State{} = state
      ) do
    case authorize_attachment(command, caller, subscriber, state) do
      :ok -> put(command, subscriber, output_sink, room_monitor, source_control?, state)
      {:error, error} -> {:reply, {:error, error}, state}
    end
  end

  @spec attach_transfer_preparation(
          struct(),
          pid(),
          pid(),
          pid() | nil,
          reference(),
          boolean(),
          String.t(),
          State.t()
        ) :: {:reply, tuple() | {:error, Error.t()}, State.t()}
  def attach_transfer_preparation(
        command,
        caller,
        subscriber,
        output_sink,
        room_monitor,
        source_control?,
        attempt_id,
        %State{} = state
      ) do
    case authorize_transfer_attachment(command, caller, subscriber, state) do
      :ok ->
        put_transfer_preparation(
          command,
          subscriber,
          output_sink,
          room_monitor,
          source_control?,
          attempt_id,
          state
        )

      {:error, error} ->
        {:reply, {:error, error}, state}
    end
  end

  @spec promote_transfer(String.t(), State.t()) ::
          {:ok, map(), State.t()} | {:error, :unavailable}
  def promote_transfer(attempt_id, %State{} = state) when is_binary(attempt_id) do
    case Enum.find(state.connections, fn {_connection_id, connection} ->
           connection.admission == :transfer_preparation and
             connection.transfer_attempt_id == attempt_id
         end) do
      {connection_id, connection} ->
        promoted = %{connection | admission: :main, transfer_attempt_id: nil}

        state = %{
          state
          | connections: Map.put(state.connections, connection_id, promoted)
        }

        # A permitted destination keeps a usable handoff after promotion so
        # subsequent agent frames are captured. Denied destinations never bind.
        # Binding failures preserve transfer readiness and any preparation handoff.
        _ =
          RecordingBinding.bind(
            promoted.participant_id,
            connection_id,
            promoted.output_sink,
            state
          )

        archive_recorder =
          ArchiveRecorder.connection_attached(
            state.archive_recorder,
            connection.attach_command,
            connection.role
          )

        state = %{state | archive_recorder: archive_recorder}

        {:ok, promoted, state}

      nil ->
        {:error, :unavailable}
    end
  end

  @spec discard_transfer(String.t(), atom(), State.t()) :: State.t()
  def discard_transfer(attempt_id, reason, %State{} = state)
      when is_binary(attempt_id) and is_atom(reason) do
    Enum.reduce(state.connections, state, fn {connection_id, connection}, state ->
      if connection.admission == :transfer_preparation and
           connection.transfer_attempt_id == attempt_id do
        send(connection.pid, {:vxpipe_connection_unavailable, reason})
        remove_by_id(connection_id, state, reason: reason)
      else
        state
      end
    end)
  end

  @spec bind_speech_to_text(struct(), pid(), pid(), pid(), pid(), State.t()) ::
          {:reply, :ok | {:error, Error.t()}, State.t()}
  def bind_speech_to_text(command, caller, subscriber, capability, ingress, %State{} = state) do
    case authorize_speech_to_text_binding(command, caller, subscriber, state) do
      :ok -> bind_with_media_policy(command, capability, ingress, state)
      {:error, error} -> {:reply, {:error, error}, state}
    end
  end

  def bind_private_speech_to_text(command, capability, ingress, %State{} = state) do
    case Map.get(state.connections, command.connection_id) do
      %{admission: :transfer_preparation, speech_to_text: nil} ->
        bind(command, capability, ingress, state)

      _not_private ->
        {:reply, {:error, speech_to_text_not_bindable(command.connection_id)}, state}
    end
  end

  def clear_private_speech_to_text(connection_id, %State{} = state) do
    case Map.get(state.connections, connection_id) do
      %{admission: :transfer_preparation} -> clear_speech_to_text(connection_id, false, state)
      _not_private -> state
    end
  end

  @spec speech_to_text_configuration(struct(), pid(), State.t()) :: tuple()
  def speech_to_text_configuration(command, caller, %State{} = state) do
    connection = Map.get(state.connections, command.connection_id)

    cond do
      command.incarnation_id != state.snapshot.incarnation_id ->
        {:error, room_incarnation_changed(state.snapshot.incarnation_id)}

      connection == nil or connection.pid != caller or
        connection.participant_id != command.participant_id or
          connection.actor_id != command.actor_id ->
        {:error, not_attached(command.connection_id)}

      connection.admission != :main ->
        {:error, speech_to_text_not_bindable(command.connection_id)}

      connection.speech_to_text != nil ->
        {:ready, connection.speech_to_text.ingress}

      true ->
        {:start, connection.role,
         ConnectionSpeechPreparation.select(command.participant_id, state)}
    end
  end

  @spec detach(struct(), pid(), pid(), State.t()) ::
          {:reply, :ok | {:error, Error.t()}, State.t()}
  def detach(command, caller, subscriber, %State{} = state) do
    case authorize_detachment(command, caller, subscriber, state) do
      :ok ->
        state = remove_by_id(command.connection_id, state, command_id: command.id)
        {:reply, :ok, state}

      {:error, error} ->
        {:reply, {:error, error}, state}
    end
  end

  @spec authorize_text(struct(), pid(), State.t()) :: {:ok, map()} | {:error, Error.t()}
  def authorize_text(command, caller, %State{} = state) do
    connection = Map.get(state.connections, command.connection_id)

    cond do
      command.incarnation_id != state.snapshot.incarnation_id ->
        {:error, room_incarnation_changed(state.snapshot.incarnation_id)}

      connection == nil or connection.pid != caller or
          connection.participant_id != command.participant_id ->
        {:error, not_attached(command.connection_id)}

      connection.admission != :main ->
        {:error, not_attached(command.connection_id)}

      Entry.admission(state) != :open ->
        {:error, opening_audio_in_progress()}

      state.startup != nil and not state.startup_ready? ->
        {:error, agent_not_ready()}

      not TextCapability.ready?(state) ->
        {:error, agent_not_ready()}

      true ->
        {:ok, state.text_capability}
    end
  end

  def remove_participant(participant_id, state) do
    Enum.reduce(state.connections, state, fn
      {id, %{participant_id: ^participant_id}}, state ->
        remove_by_id(id, state, reason: :participant_unavailable)

      _other, state ->
        state
    end)
  end

  @spec remove(reference(), term(), State.t()) :: State.t()
  def remove(monitor, reason, %State{} = state) do
    {connection_id, connection_monitors} = Map.pop(state.connection_monitors, monitor)
    state = %{state | connection_monitors: connection_monitors}
    remove_by_id(connection_id, state, reason: reason)
  end

  @spec speech_to_text_unavailable(pid(), map(), State.t()) :: State.t()
  def speech_to_text_unavailable(capability, identity, %State{} = state) do
    case authorized_speech_to_text(capability, identity, state) do
      {:ok, connection_id, _connection} -> clear_speech_to_text(connection_id, true, state)
      :error -> state
    end
  end

  @spec remove_unavailable_speech_to_text(reference(), State.t()) :: State.t()
  def remove_unavailable_speech_to_text(monitor, %State{} = state) do
    case Map.fetch(state.speech_to_text_monitors, monitor) do
      {:ok, connection_id} -> clear_speech_to_text(connection_id, true, state)
      :error -> state
    end
  end

  @doc "Releases one connection's STT binding without notifying it."
  def release_speech_to_text(connection_id, %State{} = state),
    do: clear_speech_to_text(connection_id, false, state)

  @spec authorized_speech_to_text(pid(), map(), State.t()) ::
          {:ok, String.t(), map()} | :error
  def authorized_speech_to_text(capability, identity, %State{} = state) do
    connection_id = Map.get(identity, :connection_id)
    connection = Map.get(state.connections, connection_id)

    if connection != nil and connection.speech_to_text != nil and
         connection.speech_to_text.capability == capability and
         connection.participant_id == Map.get(identity, :participant_id) and
         state.snapshot.tenant_id == Map.get(identity, :tenant_id) and
         state.snapshot.room_id == Map.get(identity, :room_id) and
         state.snapshot.incarnation_id == Map.get(identity, :incarnation_id) do
      {:ok, connection_id, connection}
    else
      :error
    end
  end

  @spec notify(map(), atom()) :: :ok
  def notify(connections, reason) do
    Enum.each(connections, fn {_connection_id, connection} ->
      send(connection.pid, {:vxpipe_connection_unavailable, reason})
    end)
  end

  @spec open_inputs(State.t()) :: State.t()
  def open_inputs(%State{} = state) do
    Enum.each(state.connections, fn {connection_id, connection} ->
      _ = STTAudioAdmission.synchronize(state, connection_id)

      if not STSSourceCutover.private_input_held?(state, connection_id),
        do: STTAudioAdmission.open_connection_input(connection)
    end)

    SpeechToSpeech.release(state)
  end

  defp authorize_attachment(command, caller, subscriber, state) do
    cond do
      caller != subscriber ->
        {:error, not_attached(command.connection_id)}

      command.incarnation_id != state.snapshot.incarnation_id ->
        {:error, room_incarnation_changed(state.snapshot.incarnation_id)}

      not MapSet.member?(state.participant_ids, command.participant_id) ->
        {:error, participant_not_found(command.participant_id)}

      not attachment_ready?(state) ->
        {:error, agent_not_ready()}

      Map.has_key?(state.connections, command.connection_id) ->
        {:error, already_attached(command.connection_id)}

      true ->
        SpeechToSpeech.authorize_connection(state, command.participant_id)
    end
  end

  defp attachment_ready?(%State{startup: startup, startup_ready?: false}) when startup != nil,
    do: true

  defp attachment_ready?(%State{text_capability_required?: false}), do: true

  defp attachment_ready?(%State{speech_to_speech_runtime: runtime}) when not is_nil(runtime),
    do: true

  defp attachment_ready?(%State{} = state), do: TextCapability.ready?(state)

  defp put(command, subscriber, output_sink, room_monitor, source_control?, state) do
    case RecordingBinding.bind(
           command.participant_id,
           command.connection_id,
           output_sink,
           state
         ) do
      :ok -> put_bound(command, subscriber, output_sink, room_monitor, source_control?, state)
      {:error, _reason} -> {:reply, {:error, recording_unavailable()}, state}
    end
  end

  defp put_bound(command, subscriber, output_sink, room_monitor, source_control?, state) do
    monitor = Process.monitor(subscriber)
    role = Map.fetch!(state.participant_roles, command.participant_id)

    connection = %{
      admission: :main,
      actor_id: command.actor_id,
      attach_command: command,
      # Identifies this binding; a reattachment by the same subscriber gets a new one.
      attachment: make_ref(),
      participant_id: command.participant_id,
      pid: subscriber,
      output_sink: output_sink,
      role: role,
      room_monitor: room_monitor,
      source_control?: source_control?,
      transfer_attempt_id: nil,
      speech_to_text: nil
    }

    state = %{
      state
      | connection_monitors: Map.put(state.connection_monitors, monitor, command.connection_id),
        connections: Map.put(state.connections, command.connection_id, connection)
    }

    RecordingBinding.input(state, connection, :attach, command.connection_id)
    VariableUpdates.track_caller(state, connection, :attach, command.connection_id)

    archive_recorder = ArchiveRecorder.connection_attached(state.archive_recorder, command, role)
    state = %{state | archive_recorder: archive_recorder}
    state = hold_new_connection(state, connection)
    state = SpeechToSpeech.maybe_start(state, Map.put(connection, :attach_command, command))
    if state.startup_ready?, do: send(subscriber, {:vxpipe_call_ready, room_monitor})
    runtime = ConnectionSpeechPreparation.select(command.participant_id, state)

    {input_mode, output_mode} = media_modes(role, state)
    {:reply, {:ok, role, runtime, :main, input_mode, output_mode, nil}, state}
  end

  defp hold_new_connection(%{pending_participant_transfer: nil} = state, _connection), do: state

  defp hold_new_connection(state, connection) do
    send(connection.pid, {
      :vxpipe_transfer_pending,
      connection.room_monitor,
      self(),
      state.pending_participant_transfer.attempt_id
    })

    :ok = Phase.audience_changed(state.pending_participant_transfer.task.pid)

    %{
      state
      | held_participant_ids: MapSet.put(state.held_participant_ids, connection.participant_id)
    }
  end

  defp put_transfer_preparation(
         command,
         subscriber,
         output_sink,
         room_monitor,
         source_control?,
         attempt_id,
         state
       ) do
    # Bind early so a permitted destination's private room assets are captured
    # even before promotion. Denied destinations never receive handoffs.
    # Recording failures preserve transfer readiness.
    _ =
      RecordingBinding.bind(
        command.participant_id,
        command.connection_id,
        output_sink,
        state
      )

    monitor = Process.monitor(subscriber)

    connection = %{
      admission: :transfer_preparation,
      actor_id: command.actor_id,
      attach_command: command,
      attachment: make_ref(),
      participant_id: command.participant_id,
      pid: subscriber,
      output_sink: output_sink,
      role: :human,
      room_monitor: room_monitor,
      source_control?: source_control?,
      speech_to_text: nil,
      transfer_attempt_id: attempt_id
    }

    state = %{
      state
      | connection_monitors: Map.put(state.connection_monitors, monitor, command.connection_id),
        connections: Map.put(state.connections, command.connection_id, connection)
    }

    {:reply, {:ok, :human, nil, :transfer_preparation, :disabled, :disabled, attempt_id}, state}
  end

  defp media_modes(:monitor, _state), do: {:disabled, :full_mix}
  defp media_modes(_role, _state), do: {:enabled, :mix_minus}

  defp authorize_speech_to_text_binding(command, caller, subscriber, state) do
    connection = Map.get(state.connections, command.connection_id)

    cond do
      caller != subscriber ->
        {:error, not_attached(command.connection_id)}

      command.incarnation_id != state.snapshot.incarnation_id ->
        {:error, room_incarnation_changed(state.snapshot.incarnation_id)}

      connection == nil or connection.pid != subscriber or
          connection.participant_id != command.participant_id ->
        {:error, not_attached(command.connection_id)}

      connection.admission != :main ->
        {:error, speech_to_text_not_bindable(command.connection_id)}

      connection.role != :human or connection.speech_to_text != nil ->
        {:error, speech_to_text_not_bindable(command.connection_id)}

      true ->
        :ok
    end
  end

  defp authorize_detachment(command, caller, subscriber, state) do
    connection = Map.get(state.connections, command.connection_id)

    cond do
      caller != subscriber ->
        {:error, not_attached(command.connection_id)}

      command.incarnation_id != state.snapshot.incarnation_id ->
        {:error, room_incarnation_changed(state.snapshot.incarnation_id)}

      connection == nil or connection.pid != subscriber or
          connection.participant_id != command.participant_id ->
        {:error, not_attached(command.connection_id)}

      true ->
        :ok
    end
  end

  defp bind_with_media_policy(command, capability, ingress, state) do
    connection = Map.fetch!(state.connections, command.connection_id).pid

    case register_speech_to_text_enforcers(
           state.media_policy_authority,
           capability,
           ingress,
           connection
         ) do
      :ok -> bind(command, capability, ingress, state)
      {:error, _reason} -> {:reply, {:error, speech_to_text_policy_unavailable()}, state}
    end
  end

  defp register_speech_to_text_enforcers(nil, _capability, _ingress, _connection), do: :ok

  defp register_speech_to_text_enforcers(authority, capability, ingress, connection) do
    with {:ok, _snapshot} <-
           MediaPolicyAuthority.register_connection_enforcers(
             authority,
             [ingress, capability],
             connection
           ) do
      :ok
    end
  end

  defp bind(command, capability, ingress, state) do
    case STTAudioAdmission.enable_source_cutover(state, command.connection_id, ingress) do
      :ok -> bind_enabled(command, capability, ingress, state)
      {:error, _reason} -> {:reply, {:error, speech_to_text_policy_unavailable()}, state}
    end
  end

  defp bind_enabled(command, capability, ingress, state) do
    capability_monitor = Process.monitor(capability)
    ingress_monitor = Process.monitor(ingress)
    connection = Map.fetch!(state.connections, command.connection_id)

    participant =
      case connection.admission do
        :main ->
          Map.get(state.participant_supervisors, command.participant_id)

        :transfer_preparation ->
          state.pending_participant_transfer.preparation.participant.participant_supervisor
      end

    speech_to_text = %{
      participant_supervisor: participant,
      capability: capability,
      capability_monitor: capability_monitor,
      ingress: ingress,
      ingress_monitor: ingress_monitor,
      turn: nil
    }

    connection = %{connection | speech_to_text: speech_to_text}

    speech_to_text_monitors =
      state.speech_to_text_monitors
      |> Map.put(capability_monitor, command.connection_id)
      |> Map.put(ingress_monitor, command.connection_id)

    state = %{
      state
      | connections: Map.put(state.connections, command.connection_id, connection),
        speech_to_text_monitors: speech_to_text_monitors
    }

    :ok = Vxpipe.CallEngine.RoomAuthority.DataInput.rebind(state)
    _ = STTAudioAdmission.synchronize(state, command.connection_id)

    if connection.admission == :main and Entry.admission(state) == :open and
         (state.startup == nil or state.startup_ready?) and
         not STSSourceCutover.private_input_held?(state, command.connection_id) do
      :ok = Ingress.open(ingress)
    end

    {:reply, :ok, state}
  end

  defp remove_by_id(nil, state, _attributes), do: state

  defp remove_by_id(connection_id, state, attributes) do
    connection = Map.get(state.connections, connection_id)

    state = DataWait.detached(state, connection_id)
    RecordingBinding.input(state, connection, :detach, connection_id)
    VariableUpdates.track_caller(state, connection, :detach, connection_id)

    # Detachment, replacement and discard invalidate the listener credential
    # before any further PCM can be enqueued. The room-wide gate alone is not
    # enough: a removed listener must not be able to queue through a stale
    # handoff. Revocation is best-effort and never blocks detachment.
    _ = RecordingBinding.revoke_connection(state.room_mixer, connection_id)

    state = TurnState.retire_connection_output(state, connection_id)
    state = SpeechToSpeech.source_disconnected(state, connection_id)
    state = clear_speech_to_text(connection_id, false, state)
    {monitor, connection_monitors} = pop_monitor(connection_id, state)

    if monitor != nil do
      Process.demonitor(monitor, [:flush])
    end

    state = %{
      state
      | connection_monitors: connection_monitors,
        connections: Map.delete(state.connections, connection_id)
    }

    state = OutputHistory.detached(state, connection_id, connection && connection.participant_id)
    state = StartupReadiness.connection_removed(connection_id, connection, state)

    if connection == nil or connection.admission != :main do
      state
    else
      archive_recorder =
        ArchiveRecorder.connection_detached(
          state.archive_recorder,
          connection_id,
          connection,
          attributes
        )

      %{state | archive_recorder: archive_recorder}
    end
  end

  defp authorize_transfer_attachment(command, caller, subscriber, state) do
    cond do
      caller != subscriber ->
        {:error, not_attached(command.connection_id)}

      command.incarnation_id != state.snapshot.incarnation_id ->
        {:error, room_incarnation_changed(state.snapshot.incarnation_id)}

      Map.has_key?(state.connections, command.connection_id) ->
        {:error, already_attached(command.connection_id)}

      true ->
        :ok
    end
  end

  defp clear_speech_to_text(connection_id, notify?, state) do
    connection = Map.get(state.connections, connection_id)

    if connection != nil and connection.speech_to_text != nil do
      speech_to_text = connection.speech_to_text
      Process.demonitor(speech_to_text.capability_monitor, [:flush])
      Process.demonitor(speech_to_text.ingress_monitor, [:flush])

      retire_policy_enforcers(
        state.media_policy_authority,
        connection.pid,
        [speech_to_text.capability, speech_to_text.ingress]
      )

      :ok =
        ParticipantCapabilitySupervisor.stop_speech_to_text(speech_to_text.capability)

      connection = %{connection | speech_to_text: nil}

      speech_to_text_monitors =
        state.speech_to_text_monitors
        |> Map.delete(speech_to_text.capability_monitor)
        |> Map.delete(speech_to_text.ingress_monitor)

      notify? =
        notify? and not RoomParticipantSupervisor.retiring?(speech_to_text.participant_supervisor)

      if notify? do
        send(connection.pid, {:vxpipe_connection_unavailable, :speech_to_text_unavailable})
      end

      state = %{
        state
        | connections: Map.put(state.connections, connection_id, connection),
          speech_to_text_monitors: speech_to_text_monitors
      }

      if notify? and state.startup != nil and not state.startup_ready? do
        StartupReadiness.capability_failed(state, :speech_to_text_unavailable)
      else
        state
      end
    else
      state
    end
  end

  defp retire_policy_enforcers(nil, _connection, _enforcers), do: :ok

  defp retire_policy_enforcers(authority, connection, enforcers) do
    case MediaPolicyAuthority.retire_connection_enforcers(authority, connection, enforcers) do
      :ok -> :ok
    end
  catch
    :exit, _reason -> :ok
  end

  defp pop_monitor(connection_id, state) do
    case Enum.find(state.connection_monitors, fn {_monitor, id} -> id == connection_id end) do
      {monitor, _connection_id} ->
        {monitor, Map.delete(state.connection_monitors, monitor)}

      nil ->
        {nil, state.connection_monitors}
    end
  end

  defp participant_not_found(participant_id) do
    Error.new(
      :participant_not_found,
      "The participant does not exist.",
      details: %{"participant_id" => participant_id}
    )
  end

  defp already_attached(connection_id) do
    Error.new(
      :connection_already_attached,
      "The connection is already attached.",
      details: %{"connection_id" => connection_id}
    )
  end

  defp not_attached(connection_id) do
    Error.new(
      :connection_not_attached,
      "The connection is not attached to this participant.",
      details: %{"connection_id" => connection_id}
    )
  end

  defp speech_to_text_not_bindable(connection_id) do
    Error.new(
      :speech_to_text_not_bindable,
      "Speech-to-text cannot be bound to this connection.",
      details: %{"connection_id" => connection_id}
    )
  end

  defp speech_to_text_policy_unavailable do
    Error.new(
      :speech_to_text_policy_unavailable,
      "Speech-to-text media policy could not be applied.",
      retryable: true
    )
  end

  defp recording_unavailable do
    Error.new(
      :recording_unavailable,
      "The configured recording path is unavailable.",
      retryable: true
    )
  end

  defp room_incarnation_changed(incarnation_id) do
    Error.new(
      :room_incarnation_changed,
      "The room incarnation has changed.",
      details: %{"incarnation_id" => incarnation_id}
    )
  end

  defp agent_not_ready do
    Error.new(:agent_not_ready, "The room agent is not ready.", retryable: true)
  end

  defp opening_audio_in_progress do
    Error.new(
      :opening_audio_in_progress,
      "Caller input is not admitted until the opening audio finishes.",
      retryable: true
    )
  end
end
