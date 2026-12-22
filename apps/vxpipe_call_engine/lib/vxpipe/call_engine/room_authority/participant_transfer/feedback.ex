defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Feedback do
  @moduledoc "Announces a refused keypad transfer once, after the source has recovered."
  alias Vxpipe.CallEngine.{KeypadPress, RoomAuthority}
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech
  alias Vxpipe.CallEngine.RoomAuthority.{AgentNotification, TextCapability, TurnState}

  @message "The transfer didn't go through. I can still help you here."

  def recovered(state, %{trigger: %KeypadPress{}} = request, cause)
      when cause in [:transfer_guardrail_blocked, :transfer_guardrail_unavailable] do
    with {_, activation, capability} <- RoomAuthority.active_participant(state),
         true <-
           activation == request.source_activation_id and capability == request.source_capability,
         {:ok, connection} <- Map.fetch(state.connections, request.connection_id),
         true <- connection.attachment == request.attachment do
      announce(state, request.connection_id)
    else
      _ -> state
    end
  end

  def recovered(state, _, _), do: state

  defp announce(%{speech_to_speech_capability: %{pid: pid}} = state, _) do
    SpeechToSpeech.transfer_denied(pid)
    state
  end

  defp announce(%{text_capability: %{}} = state, id) do
    with {:ok, command} <- AgentNotification.new(state, id, @message),
         :ok <- TextCapability.fixed_greeting(state.text_capability, command, @message) do
      TurnState.put(state, command)
    else
      _ -> state
    end
  end

  defp announce(state, _), do: state
end
