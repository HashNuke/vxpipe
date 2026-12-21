defmodule Vxpipe.CallEngine.RoomAuthority.EndCall do
  @moduledoc false

  require Logger

  alias Vxpipe.CallEngine.{Error, RoomRecording}

  alias Vxpipe.CallEngine.RoomAuthority.{
    CallerAnswer,
    ParticipantTransfer,
    SpeechToSpeech,
    State,
    TextCapability
  }

  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.Tools, as: STSTools
  alias Vxpipe.CallEngine.Tool.Context

  def complete(state), do: ParticipantTransfer.room_failed(:call_ended, finish_recording(state))

  # Freeze the cutoff at the decision to stop, before waiting for either
  # media process. The room supervisor shuts both down when we exit.
  def finish_recording(%{recording: %{clock: clock, report_failure: report}} = state) do
    case RoomRecording.finish(state.snapshot.incarnation_id, clock.()) do
      :ok ->
        :ok

      {:error, _reason} ->
        # A blocked recorder may outlive the archive's cutoff. Mark the loss
        # here while the authority still owns the open archive.
        if report, do: report.()
        Logger.warning("recording_finish_failed", room_id: state.snapshot.room_id)
    end

    state
  end

  def finish_recording(state), do: state

  def no_key_pressed(state), do: {:stop, {:shutdown, :no_key_pressed}, complete(state)}

  def sts_tool_hangup(capability, scope, state) do
    if STSTools.platform_effect_current?(state, capability, scope),
      do: tool_hangup(capability, scope.context, state),
      else: {:noreply, state}
  end

  def tool_hangup(_capability, _context, %{action_announcement: pending} = state)
      when not is_nil(pending), do: {:noreply, state}

  def tool_hangup(capability, context, state) do
    case authorize(capability, context, state) do
      :ok ->
        {:stop, {:shutdown, :agent_hangup}, complete(state)}

      {:error, %Error{}} ->
        {:noreply, state}
    end
  end

  @spec remote_hangup(String.t(), State.t()) ::
          {:stop, {:shutdown, :remote_hangup}, :ok, State.t()}
          | {:reply, {:error, :room_unavailable}, State.t()}
  def remote_hangup(incarnation_id, %State{} = state) do
    if incarnation_id == state.snapshot.incarnation_id do
      {:stop, {:shutdown, :remote_hangup}, :ok, complete(state)}
    else
      {:reply, {:error, :room_unavailable}, state}
    end
  end

  @spec api_hangup(String.t(), State.t()) ::
          {:stop, {:shutdown, :api_hangup}, :ok, State.t()}
          | {:reply, {:error, :room_unavailable}, State.t()}
  def api_hangup(incarnation_id, %State{} = state) do
    if incarnation_id == state.snapshot.incarnation_id do
      {:stop, {:shutdown, :api_hangup}, :ok, complete(state)}
    else
      {:reply, {:error, :room_unavailable}, state}
    end
  end

  @spec authorize(pid(), Context.t(), State.t()) :: :ok | {:error, Error.t()}
  def authorize(capability, %Context{} = context, %State{} = state) when is_pid(capability) do
    connection = Map.get(state.connections, context.connection_id)

    cond do
      TextCapability.current?(state, capability) and
        context.tenant_id == state.snapshot.tenant_id and
        context.room_id == state.snapshot.room_id and
        context.incarnation_id == state.snapshot.incarnation_id and
        connection != nil and
        connection.participant_id == context.source_participant_id and
          state.text_capability.participant_id == context.agent_participant_id ->
        terminal_authorize(state, context)

      SpeechToSpeech.current?(state, capability) and
        context.tenant_id == state.snapshot.tenant_id and
        context.room_id == state.snapshot.room_id and
        context.incarnation_id == state.snapshot.incarnation_id and
        connection != nil and
        connection.participant_id == context.source_participant_id and
        state.speech_to_speech_capability != nil and
          state.speech_to_speech_capability.participant_id == context.agent_participant_id ->
        terminal_authorize(state, context)

      true ->
        {:error,
         Error.new(
           :unauthorized_call_end,
           "The call cannot be ended by this tool invocation."
         )}
    end
  end

  # Defence in depth for the preflight gate: an engine turn must not end
  # the call while the caller's answer is outstanding. Caller (`:caller`) and
  # native STS (`:sts`) turns bypass the floor; explicitly requested goodbyes
  # still pass. The preflight runs before `begin_submission/0` so it never
  # blocks the coordinator cancel path; this revalidates races where the floor
  # rose after preflight.
  defp terminal_authorize(state, context) do
    case CallerAnswer.terminal_admission(state, context) do
      :ok ->
        :ok

      {:error, :caller_answer_pending} ->
        {:error,
         Error.new(
           :caller_answer_pending,
           "The call cannot end while the caller's answer is outstanding."
         )}
    end
  end
end
