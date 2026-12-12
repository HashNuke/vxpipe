defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantSpeech do
  @moduledoc """
  Releases the speech a participant generation owns before that generation
  stops: STT bindings, the room's TTS binding and the STS allocation. Each
  release demonitors with flush, retires policy enforcers where the speech has
  them, then stops the tree. Bindings of a later generation with the same
  participant ID are untouched.
  """

  alias Vxpipe.CallEngine.RoomAuthority.{ConnectionLifecycle, SpeechToSpeech, Startup, State}

  @doc """
  Returns the released state and whether agent speech (TTS or STS) was released.
  `agent_speech?: false` leaves TTS and STS to their own DOWN handling:
  `ParticipantLifecycle.remove/3` passes `state.startup_ready?`, so a loss
  before startup is ready stays a startup failure.
  """
  @spec release(State.t(), String.t(), term(), keyword()) :: {State.t(), boolean()}
  def release(%State{} = state, participant_id, participant, options \\ []) do
    state = release_speech_to_text(state, participant_id, participant)

    if Keyword.get(options, :agent_speech?, true) do
      {state, voice?} = release_text_to_speech(state, participant_id, participant)
      {state, sts?} = release_speech_to_speech(state, participant_id, participant)
      {state, voice? or sts?}
    else
      {state, false}
    end
  end

  defp release_speech_to_text(state, participant_id, participant) do
    Enum.reduce(state.connections, state, fn
      {id,
       %{
         participant_id: ^participant_id,
         speech_to_text: %{participant_supervisor: ^participant}
       }},
      state ->
        ConnectionLifecycle.release_speech_to_text(id, state)

      _other, state ->
        state
    end)
  end

  defp release_text_to_speech(
         %State{
           text_to_speech_capability:
             %{participant_id: participant_id, participant_supervisor: participant} = voice
         } = state,
         participant_id,
         participant
       ) do
    _ = Startup.discard_text_to_speech(voice, state)
    {%{state | text_to_speech_capability: nil}, true}
  end

  defp release_text_to_speech(state, _participant_id, _participant), do: {state, false}

  defp release_speech_to_speech(
         %State{
           speech_to_speech_capability: %{
             participant_id: participant_id,
             participant_supervisor: participant
           }
         } = state,
         participant_id,
         participant
       ),
       do: {SpeechToSpeech.stop(state), true}

  defp release_speech_to_speech(state, _participant_id, _participant), do: {state, false}
end
