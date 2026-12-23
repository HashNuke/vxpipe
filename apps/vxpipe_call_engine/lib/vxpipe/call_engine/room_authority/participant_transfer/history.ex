defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.History do
  @moduledoc false

  alias Vxpipe.CallEngine.Archive.Recorder
  alias Vxpipe.CallEngine.{Id, KeypadPress}
  alias Vxpipe.CallEngine.RoomAuthority.State
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  @failure_causes [
    :call_ended,
    :staff_busy,
    :staff_rejected,
    :staff_connection_failed,
    :staff_unanswered,
    :caller_id_rejected,
    :deadline_elapsed,
    :destination_commit_unavailable,
    :destination_connection_unavailable,
    :destination_media_unavailable,
    :destination_participant_unavailable,
    :destination_plan_unavailable,
    :destination_speech_to_text_unavailable,
    :destination_text_to_speech_unavailable,
    :preparation_process_down,
    :preparation_supervisor_unavailable,
    :source_authority_changed,
    :transfer_guardrail_blocked,
    :transfer_guardrail_unavailable
  ]

  @type failure_cause ::
          :staff_not_dialed
          | :staff_busy
          | :staff_rejected
          | :staff_connection_failed
          | :staff_unanswered
          | :call_ended
          | :caller_id_rejected
          | :deadline_elapsed
          | :destination_commit_unavailable
          | :destination_connection_unavailable
          | :destination_media_unavailable
          | :destination_participant_unavailable
          | :destination_plan_unavailable
          | :destination_speech_to_text_unavailable
          | :destination_text_to_speech_unavailable
          | :preparation_process_down
          | :preparation_supervisor_unavailable
          | :source_authority_changed
          | :transfer_guardrail_blocked
          | :transfer_guardrail_unavailable

  @type restoration_outcome :: :not_required | :completed | :failed | :timed_out

  @spec started(State.t(), Request.t()) :: State.t()
  def started(%State{} = state, %Request{} = request) do
    record(state, :participant_transfer_started, request, identity_payload(request))
  end

  @spec completed(State.t(), Request.t()) :: State.t()
  def completed(%State{} = state, %Request{} = request) do
    record(
      state,
      :participant_transfer_completed,
      request,
      Map.put(identity_payload(request), "outcome", "completed")
    )
  end

  @spec failed(State.t(), Request.t(), failure_cause()) :: State.t()
  def failed(%State{} = state, %Request{} = request, cause) do
    failed(state, request, cause, :not_required)
  end

  @spec failed(State.t(), Request.t(), failure_cause(), restoration_outcome()) :: State.t()
  def failed(%State{} = state, %Request{} = request, cause, restoration) do
    payload =
      request
      |> identity_payload()
      |> Map.put("cause", cause |> normalize_cause() |> Atom.to_string())
      |> Map.put("outcome", "failed")
      |> Map.put("restoration", restoration |> normalize_restoration() |> Atom.to_string())

    record(state, :participant_transfer_failed, request, payload)
  end

  defp record(state, kind, request, payload) do
    archive_recorder =
      Recorder.internal_fact(state.archive_recorder, kind,
        id: Id.generate(:event),
        participant_id: request.source_participant_id,
        activation_id: request.source_activation_id,
        source_participant_id: request.caller_participant_id,
        connection_id: request.connection_id,
        command_id: request.command_id,
        correlation_id: request.correlation_id,
        tool_call_id: request.tool_call_id,
        occurred_at: DateTime.utc_now(:millisecond),
        payload: payload
      )

    state = %{state | archive_recorder: archive_recorder}

    case {request.trigger, kind} do
      {%KeypadPress{} = press, :participant_transfer_completed} ->
        KeypadPress.record(press, :applied, state)

      {%KeypadPress{} = press, :participant_transfer_failed} ->
        KeypadPress.record(press, {:failed, payload["cause"]}, state)

      _ ->
        state
    end
  end

  defp identity_payload(request) do
    %{
      "trigger" => trigger(request),
      "destination_flow_key" => request.destination_flow_key,
      "destination_participant_id" => request.destination_participant_id,
      "source_flow_key" => request.source_flow_key
    }
  end

  defp trigger(%Request{trigger: %Vxpipe.CallEngine.EntryHandoff{reason: reason}}),
    do: %{"type" => "entry", "reason" => Atom.to_string(reason)}

  defp trigger(%Request{trigger: :model, tool_call_id: id}),
    do: %{"type" => "model", "tool_call_id" => id}

  defp trigger(%Request{trigger: %KeypadPress{} = press}), do: KeypadPress.trigger(press)

  defp normalize_cause(:staff_not_dialed), do: :destination_connection_unavailable
  defp normalize_cause(cause) when cause in @failure_causes, do: cause
  defp normalize_cause(_cause), do: :preparation_process_down

  defp normalize_restoration(restoration)
       when restoration in [:not_required, :completed, :failed, :timed_out],
       do: restoration

  defp normalize_restoration(_restoration), do: :failed
end
