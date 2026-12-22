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

  def complete(state, reason) do
    Vxpipe.CallEngine.Archive.Recorder.ended(state.archive_recorder, reason)
    ParticipantTransfer.room_failed(:call_ended, finish_recording(state))
  end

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

  def no_key_pressed(state),
    do: {:stop, {:shutdown, :no_key_pressed}, complete(state, :no_key_pressed)}

  # Native output retires only after both generation and local playback
  # complete, or after an interruption fences the sink.
  @playback_limit_ms 5_000
  def sts_tool_hangup(capability, scope, state) do
    state = discard_retired_hangup(state)

    cond do
      not STSTools.platform_effect_current?(state, capability, scope) ->
        {:noreply, state}

      not is_nil(state.sts_hangup) ->
        {:noreply, state}

      map_size(state.sts_turns) == 0 ->
        tool_hangup(capability, scope.context, state)

      true ->
        timer = :erlang.start_timer(@playback_limit_ms, self(), :sts_hangup)
        turns = Map.new(state.sts_turns, fn {id, turn} -> {id, turn.source_sequence} end)
        pending = %{timer: timer, capability: capability, scope: scope, turns: turns}
        {:noreply, %{state | sts_hangup: pending}}
    end
  end

  @doc false
  def protected_turn?(%{source_sequence: sequence}, expected), do: sequence == expected
  def protected_turn?(_, _), do: false

  defp discard_retired_hangup(%{sts_hangup: nil} = state), do: state

  defp discard_retired_hangup(%{sts_hangup: pending} = state) do
    if STSTools.platform_effect_current?(state, pending.capability, pending.scope) do
      state
    else
      Process.cancel_timer(pending.timer)
      %{state | sts_hangup: nil}
    end
  end

  def settle_sts_hangup(%{sts_hangup: nil} = state), do: {:noreply, state}

  def settle_sts_hangup(state) do
    playing? =
      Enum.any?(state.sts_hangup.turns, fn {id, sequence} ->
        protected_turn?(Map.get(state.sts_turns, id), sequence)
      end)

    unless playing? do
      Process.cancel_timer(state.sts_hangup.timer)
      expire_sts_hangup(state.sts_hangup.timer, state)
    else
      {:noreply, state}
    end
  end

  def expire_sts_hangup(
        timer,
        %{sts_hangup: %{timer: timer, capability: pid, scope: scope}} = state
      ) do
    state = %{state | sts_hangup: nil}

    if STSTools.platform_effect_current?(state, pid, scope),
      do: tool_hangup(pid, scope.context, state),
      else: {:noreply, state}
  end

  def expire_sts_hangup(_, state), do: {:noreply, state}

  def tool_hangup(_capability, _context, %{action_announcement: pending} = state)
      when not is_nil(pending), do: {:noreply, state}

  def tool_hangup(capability, context, state) do
    case authorize(capability, context, state) do
      :ok ->
        {:stop, {:shutdown, :agent_hangup}, complete(state, :agent_hangup)}

      {:error, %Error{}} ->
        {:noreply, state}
    end
  end

  # A transport detaching may reconnect. Only a terminal event from the
  # accepted phone leg can end a staff conversation.
  def staff_hangup(
        owner,
        id,
        %State{
          accepted_staff: %{participant_id: id, outbound_leg: %{owner: owner}},
          participant_transfer_runtime: %{plan: plan}
        } = state
      )
      when is_pid(owner) do
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    others =
      state.participant_ids
      |> MapSet.difference(state.committed_departures)
      |> MapSet.delete(caller.participant_id)
      |> MapSet.delete(id)

    pending = not is_nil(state.pending_participant_transfer)

    if last_staff?(pending, MapSet.size(others)),
      do: {:stop, {:shutdown, :remote_hangup}, complete(state, :remote_hangup)},
      else: {:noreply, %{state | accepted_staff: Map.put(state.accepted_staff, :hung_up?, true)}}
  end

  def staff_hangup(_owner, _id, state), do: {:noreply, state}

  # A failed transfer restores its source. Recheck a terminal departure
  # after that transition, using the same leg identity as the original event.
  def resume_staff(
        %{accepted_staff: %{hung_up?: true, participant_id: id, outbound_leg: %{owner: owner}}} =
          state
      ) do
    send(self(), {:vxpipe_staff_hangup, owner, id})
    state
  end

  def resume_staff(state), do: state

  @doc false
  def last_staff?(pending, others), do: not pending and others == 0

  @spec remote_hangup(String.t(), State.t()) ::
          {:stop, {:shutdown, :remote_hangup}, :ok, State.t()}
          | {:reply, {:error, :room_unavailable}, State.t()}
  def remote_hangup(incarnation_id, %State{} = state) do
    if incarnation_id == state.snapshot.incarnation_id do
      {:stop, {:shutdown, :remote_hangup}, :ok, complete(state, :remote_hangup)}
    else
      {:reply, {:error, :room_unavailable}, state}
    end
  end

  @spec api_hangup(String.t(), State.t()) ::
          {:stop, {:shutdown, :api_hangup}, :ok, State.t()}
          | {:reply, {:error, :room_unavailable}, State.t()}
  def api_hangup(incarnation_id, %State{} = state) do
    if incarnation_id == state.snapshot.incarnation_id do
      {:stop, {:shutdown, :api_hangup}, :ok, complete(state, :api_hangup)}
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
