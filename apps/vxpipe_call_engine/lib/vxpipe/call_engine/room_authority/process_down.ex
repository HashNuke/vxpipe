defmodule Vxpipe.CallEngine.RoomAuthority.ProcessDown do
  @moduledoc false

  alias Vxpipe.CallEngine.RoomAuthority.{
    CallerIdle,
    IdleWait,
    ConnectionLifecycle,
    EndCall,
    Entry,
    OutgoingAdmission,
    OutgoingCall,
    ParticipantLifecycle,
    ParticipantTransfer,
    STSSourceCutover,
    SpeechToSpeech,
    StartupReadiness
  }

  def handle(monitor, reason, state) when is_map_key(state.data_deliveries, monitor) do
    {:noreply, Vxpipe.CallEngine.RoomAuthority.DataWait.worker_down(state, monitor, reason)}
  end

  def handle(monitor, _reason, %{data_wait: %{cue: %{monitor: monitor}}} = state)
      when is_reference(monitor) do
    state = Vxpipe.CallEngine.RoomAuthority.DataPlayback.lost(state)
    {:noreply, CallerIdle.reconcile(state)}
  end

  def handle(monitor, _reason, %{data_playback: %{monitor: monitor, wait: wait}} = state) do
    if state.data_wait == nil, do: Vxpipe.CallEngine.RoomAuthority.DataInput.release(state, wait)
    {:noreply, CallerIdle.reconcile(%{state | data_playback: nil})}
  end

  def handle(monitor, _reason, %{entry_run: %{monitor: monitor}} = state) do
    StartupReadiness.failed(state, :entry_start_failed)
    {:stop, :entry_start_failed, state}
  end

  def handle(
        monitor,
        _reason,
        %{action_announcement: %{worker_monitor: worker, connection_monitor: connection}} = state
      )
      when monitor == worker or monitor == connection,
      do: Vxpipe.CallEngine.RoomAuthority.ActionAnnouncement.cancel(state)

  def handle(
        monitor,
        _reason,
        %{outgoing_admission: %{status: :pending, monitor: monitor}} = state
      )
      when is_reference(monitor),
      do: {:stop, {:shutdown, OutgoingAdmission.abandoned_reason(state)}, state}

  def handle(monitor, reason, %{outgoing_call: %{monitor: monitor}} = state)
      when is_reference(monitor), do: OutgoingCall.owner_down(monitor, reason, state)

  def handle(monitor, reason, %{outgoing_call: %{task: %Task{ref: monitor}}} = state),
    do: OutgoingCall.owner_down(monitor, reason, state)

  def handle(
        monitor,
        _reason,
        %{startup: startup, startup_ready?: false, text_to_speech_capability: %{monitor: monitor}} =
          state
      )
      when startup != nil,
      do: StartupReadiness.reply({:error, :text_to_speech_unavailable}, state)

  def handle(
        monitor,
        _reason,
        %{
          text_to_speech_capability: %{monitor: monitor, pid: capability},
          action_announcement: %{capability: capability}
        } = state
      ),
      do: Vxpipe.CallEngine.RoomAuthority.ActionAnnouncement.renderer_unavailable(state)

  def handle(monitor, _reason, %{text_to_speech_capability: %{monitor: monitor}} = state) do
    ConnectionLifecycle.notify(state.connections, :agent_unavailable)
    {:noreply, %{state | text_to_speech_capability: nil}}
  end

  def handle(monitor, reason, %{media_policy_monitor: monitor} = state)
      when is_reference(monitor) do
    {:stop, :shutdown, ParticipantTransfer.room_failed(reason, state)}
  end

  def handle(
        monitor,
        _reason,
        %{speech_to_speech_monitor: monitor, speech_to_speech_ready?: false} = state
      )
      when is_reference(monitor),
      do: StartupReadiness.reply({:error, :speech_to_speech_unavailable}, state)

  def handle(monitor, reason, state) do
    if StartupReadiness.player_down?(monitor, state) do
      StartupReadiness.reply({:error, :wait_player_unavailable}, state)
    else
      process_down(monitor, reason, state)
    end
  end

  defp process_down(monitor, reason, state) do
    case IdleWait.worker_down(monitor, state) do
      {:handled, state} -> {:noreply, CallerIdle.reconcile(state)}
      :unhandled -> process_transfer_down(monitor, reason, state)
    end
  end

  defp process_transfer_down(monitor, reason, state) do
    case ParticipantTransfer.worker_down(monitor, reason, state) do
      {:handled, state} ->
        {:noreply, state}

      :unhandled ->
        if Entry.worker_down?(state, monitor) do
          Entry.opening_failed(state)
        else
          state =
            cond do
              Map.has_key?(state.participant_monitors, monitor) ->
                participant_id = Map.fetch!(state.participant_monitors, monitor)
                state = ParticipantLifecycle.remove(monitor, reason, state)

                state
                |> ParticipantTransfer.promote_connection_after_source_exit(participant_id)
                |> EndCall.resume_staff()

              Map.has_key?(state.connection_monitors, monitor) ->
                connection_id = Map.fetch!(state.connection_monitors, monitor)
                state = ConnectionLifecycle.remove(monitor, reason, state)
                state = STSSourceCutover.connection_down(connection_id, state)

                case ParticipantTransfer.connection_down(connection_id, state) do
                  {:handled, state} -> state
                  :unhandled -> state
                end

              Map.has_key?(state.speech_to_text_monitors, monitor) ->
                ConnectionLifecycle.remove_unavailable_speech_to_text(monitor, state)

              state.speech_to_speech_monitor != nil and state.speech_to_speech_monitor == monitor ->
                SpeechToSpeech.handle_unavailable(
                  state,
                  state.speech_to_speech_capability.pid,
                  reason
                )

              state.text_capability != nil and state.text_capability.monitor != nil and
                  state.text_capability.monitor == monitor ->
                ConnectionLifecycle.notify(state.connections, :agent_unavailable)
                %{state | text_capability: nil}

              true ->
                state
            end

          {:noreply, CallerIdle.reconcile(state)}
        end
    end
  end
end
