defmodule Vxpipe.Gateway.Telephony.MediaSession.TransferControl do
  @moduledoc false

  alias Vxpipe.CallEngine.Command.ParticipantTransferControl
  alias Vxpipe.CallEngine.ConnectionAttachment

  def await_briefing_mark(state) do
    # The local output has delivered every packet. The carrier echoes this mark
    # after playing the queued briefing on the staff leg.
    mark = make_ref()

    send(
      state.socket_owner,
      {:vxpipe_playback_command, state.stream_id, :briefing_drain, self(), mark}
    )

    %{state | briefing_mark: mark}
  end

  def reply(action, state) do
    case transfer_control_outcome(action, state) do
      {:ok, state} -> {:reply, :ok, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  defp transfer_control_outcome(
         :accept,
         %{transfer_acceptance_ready?: false, attachment: %{admission: :transfer_preparation}} =
           state
       ),
       do: {:ok, state}

  defp transfer_control_outcome(action, state) do
    cond do
      MapSet.member?(state.reported_transfer_controls, action) ->
        {:ok, state}

      match?(
        %ConnectionAttachment{admission: :transfer_preparation},
        state.attachment
      ) ->
        submit_transfer_control(action, state)

      true ->
        {:error, :transfer_not_pending}
    end
  end

  defp submit_transfer_control(action, state) do
    with {:ok, command} <-
           transfer_control_command(state, state.attachment.transfer_attempt_id, action),
         :ok <- state.engine.participant_transfer_control(command) do
      reported = MapSet.put(state.reported_transfer_controls, action)
      ready? = action != :accept and state.transfer_acceptance_ready?
      {:ok, %{state | reported_transfer_controls: reported, transfer_acceptance_ready?: ready?}}
    else
      {:error, %Vxpipe.CallEngine.Error{code: :participant_transfer_not_ready}} -> {:ok, state}
      error -> error
    end
  end

  defp transfer_control_command(state, attempt_id, action) do
    ParticipantTransferControl.new(
      tenant_id: state.binding.tenant_id,
      actor_id: state.actor_id,
      room_id: state.binding.room_id,
      incarnation_id: state.binding.incarnation_id,
      participant_id: state.binding.participant_id,
      connection_id: state.connection_id,
      attempt_id: attempt_id,
      action: action,
      deadline: DateTime.add(DateTime.utc_now(), 5, :second)
    )
  end
end
