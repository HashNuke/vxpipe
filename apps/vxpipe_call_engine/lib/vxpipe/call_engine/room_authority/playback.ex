defmodule Vxpipe.CallEngine.RoomAuthority.Playback do
  @moduledoc "Routes playback evidence to the active transfer or conversational output."

  alias Vxpipe.CallEngine.RoomAuthority.{
    ActionAnnouncement,
    AgentOutput,
    ParticipantTransfer,
    Entry,
    CallerIdle,
    StartupReadiness
  }

  def unavailable(
        capability,
        %{startup: startup, startup_ready?: false, text_to_speech_capability: %{pid: capability}} =
          state
      )
      when startup != nil,
      do: StartupReadiness.reply({:error, :text_to_speech_unavailable}, state)

  def unavailable(
        capability,
        %{
          action_announcement: %{capability: capability},
          text_to_speech_capability: %{pid: capability}
        } = state
      ),
      do: ActionAnnouncement.renderer_unavailable(state)

  def unavailable(capability, state) do
    case ParticipantTransfer.text_to_speech_unavailable(capability, state) do
      {:handled, reply} ->
        reply

      :unhandled ->
        if Entry.voice?(state, capability) do
          Entry.opening_failed(state)
        else
          state = AgentOutput.unavailable(capability, state)
          {:noreply, CallerIdle.reconcile(state)}
        end
    end
  end

  def handle_text_to_speech_playback(
        capability,
        %{purpose: :action_announcement} = request,
        status,
        state
      ),
      do: ActionAnnouncement.playback(capability, request, status, state)

  def handle_text_to_speech_playback(
        capability,
        %{purpose: :opening_audio} = request,
        status,
        state
      ),
      do: Entry.text_playout(state, capability, request, status)

  def handle_text_to_speech_playback(capability, request, status, state) do
    case ParticipantTransfer.playback(capability, request, status, state) do
      {:handled, reply} ->
        reply

      :unhandled ->
        state = AgentOutput.playback(capability, request, status, state)

        if status in [:completed, :discarded] do
          {:noreply, CallerIdle.reconcile(state)}
        else
          {:noreply, state}
        end
    end
  end
end
