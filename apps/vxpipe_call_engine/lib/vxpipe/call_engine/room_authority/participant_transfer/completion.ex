defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Completion do
  @moduledoc false

  alias Vxpipe.CallEngine.KeypadPress

  alias Vxpipe.CallEngine.Event.ToolCallCompleted
  alias Vxpipe.CallEngine.Id

  alias Vxpipe.CallEngine.RoomAuthority.{
    CallerIdle,
    Entry,
    EventPublisher,
    FirstMessage,
    ParticipantTransfer,
    StartupReadiness,
    State
  }

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.{History, Pending, Phase, Progress}
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  @spec finish(Pending.t(), map(), State.t()) :: State.t()
  def finish(%Pending{} = pending, result, %State{} = state) do
    {outbound_leg, released} = release_staff(state, pending.request)

    case Phase.finish(pending, outbound_leg) do
      :ok ->
        Progress.publish(pending, :completed, [], state)
        state = History.completed(released, pending.request)
        state = publish(pending.request, result, state)
        Pending.reply(pending, {:ok, result})

        state = start_first_message(state, pending.request.caller_participant_id)

        if pending.request.source_flow_key == "__entry__",
          do: CallerIdle.reconcile(state),
          else: state

      {:error, _reason} ->
        Progress.publish(pending, :failed, [], state, :destination_commit_unavailable)
        Pending.reply(pending, {:error, :unavailable})
        History.failed(state, pending.request, :destination_commit_unavailable, :failed)
        exit(Pending.failure_reason(pending, state, :shutdown))
    end
  end

  @spec result(Request.t()) :: map()
  def result(%Request{} = request) do
    %{
      "destination" => request.destination_flow_key,
      "status" => "completed"
    }
  end

  @spec publish(Request.t(), map(), State.t()) :: State.t()
  def publish(
        %Request{source_activation_id: activation} = request,
        _result,
        %{entry_run: %{binding: {_, activation, _}}} = state
      ) do
    state
    |> Entry.release()
    |> ParticipantTransfer.retire_source(
      request.source_capability,
      request.source_participant_id
    )
    |> StartupReadiness.release()
  end

  def publish(%Request{trigger: %KeypadPress{}} = request, _result, state) do
    ParticipantTransfer.retire_source(
      state,
      request.source_capability,
      request.source_participant_id
    )
  end

  def publish(%Request{} = request, result, %State{} = state) when is_map(result) do
    connection = Map.fetch!(state.connections, request.connection_id)

    event = %ToolCallCompleted{
      id: Id.generate(:event),
      sequence: state.next_sequence,
      tenant_id: request.tenant_id,
      room_id: request.room_id,
      incarnation_id: request.incarnation_id,
      participant_id: request.source_participant_id,
      source_participant_id: request.caller_participant_id,
      connection_id: request.connection_id,
      command_id: request.command_id,
      correlation_id: request.correlation_id,
      tool_call_id: request.tool_call_id,
      name: "transfer",
      result: result,
      occurred_at: DateTime.utc_now(:millisecond)
    }

    state
    |> EventPublisher.publish(connection.pid, event)
    |> Vxpipe.CallEngine.RoomAuthority.ToolCalls.forget_background(request.tool_call_id)
    |> Map.update!(:next_sequence, &(&1 + 1))
  end

  defp release_staff(
         %State{accepted_staff: %{participant_id: id, outbound_leg: leg}} = state,
         %Request{source_participant_id: id}
       ),
       do: {leg, %{state | accepted_staff: nil}}

  defp release_staff(state, _request), do: {nil, state}

  defp start_first_message(state, caller_participant_id) do
    case FirstMessage.start(state) do
      {:ok, state} -> state
      {:error, _error} -> %{state | first_message: FirstMessage.completed(caller_participant_id)}
    end
  end
end
