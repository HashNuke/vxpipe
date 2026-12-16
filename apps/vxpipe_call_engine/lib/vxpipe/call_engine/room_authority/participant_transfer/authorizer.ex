defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Authorizer do
  @moduledoc false

  alias Vxpipe.CallEngine.KeypadPress

  alias Vxpipe.CallEngine.RoomAuthority.{CallerAnswer, State}
  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Runtime
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  @spec authorize(Request.t(), State.t()) :: :ok | {:error, :rejected}
  def authorize(request, state) do
    with :ok <- authorize_source(request, state) do
      if Vxpipe.CallEngine.DataRequest.Access.transfer?(
           state.participant_transfer_runtime.plan,
           request
         ), do: :ok, else: {:error, :rejected}
    end
  end

  def authorize_source(
        %Request{} = request,
        %State{participant_transfer_runtime: %Runtime{} = runtime} = state
      ) do
    source = Map.get(runtime.plan.participants, request.source_flow_key)
    destination = Map.get(runtime.plan.participants, request.destination_flow_key)
    connection = Map.get(state.connections, request.connection_id)

    if state.snapshot.tenant_id == request.tenant_id and
         state.snapshot.room_id == request.room_id and
         state.snapshot.incarnation_id == request.incarnation_id and
         source != nil and source_authorized?(source, request, state) and
         source.participant_id == request.source_participant_id and
         transferable_destination?(destination) and
         destination.participant_id == request.destination_participant_id and
         available_destination?(request, state) and
         connection != nil and connection.participant_id == request.caller_participant_id do
      terminal_authorize(state, request)
    else
      {:error, :rejected}
    end
  end

  def authorize_source(%Request{}, %State{}), do: {:error, :rejected}

  # Defence in depth for the preflight gate: an engine turn must not
  # transfer the call while the caller's answer is outstanding. Caller
  # (`:caller`) and native STS (`:sts`) turns bypass the floor, so explicitly
  # requested transfers still pass. This revalidates races where the floor rose
  # after preflight.
  defp terminal_authorize(state, request) do
    case CallerAnswer.terminal_admission(state, request) do
      :ok ->
        :ok

      {:error, :caller_answer_pending} ->
        {:error, :rejected}
    end
  end

  defp source_authorized?(
         source,
         %Request{trigger: %Vxpipe.CallEngine.EntryHandoff{activation_id: activation}} = request,
         state
       ) do
    source.kind == :entry and request.request_origin == :entry and
      request.trigger.reason in [:opening_completed, :key_wait_elapsed] and
      activation == request.source_activation_id and
      Vxpipe.CallEngine.RoomAuthority.active_participant(state) ==
        {source, activation, request.source_capability} and
      request.destination_flow_key == state.participant_transfer_runtime.plan.entry_receiver and
      request.destination_flow_key in Vxpipe.CallEngine.Flow.Participant.transfer_allowlist(
        source
      )
  end

  defp source_authorized?(
         source,
         %Request{trigger: %KeypadPress{key: key, pressed_by: presser}} = request,
         state
       ) do
    allowlist = Vxpipe.CallEngine.Flow.Participant.transfer_allowlist(source)
    active = Vxpipe.CallEngine.RoomAuthority.active_participant(state)

    active == {source, request.source_activation_id, request.source_capability} and
      keypad_destination_allowed?(allowlist, request, state) and
      Enum.any?(
        source.keypad_actions,
        &(&1.type == :transfer and &1.key == key and
            &1.pressed_by == presser and &1.participant == request.destination_flow_key)
      )
  end

  defp source_authorized?(source, %Request{trigger: :model} = request, state) do
    source.kind == :agent and request.destination_flow_key in source.transfers and
      source_voice_authorized?(state, request)
  end

  defp keypad_destination_allowed?(nil, request, state) do
    match?(
      %{kind: :agent},
      Map.get(state.participant_transfer_runtime.plan.participants, request.destination_flow_key)
    )
  end

  defp keypad_destination_allowed?(allowlist, request, _state),
    do: request.destination_flow_key in allowlist

  defp source_voice_authorized?(state, request) do
    text_voice_authorized?(state, request) or sts_voice_authorized?(state, request)
  end

  defp text_voice_authorized?(state, request) do
    state.text_capability != nil and
      state.text_capability.participant_id == request.source_participant_id and
      state.text_capability.activation_id == request.source_activation_id and
      GenServer.whereis(state.text_capability.pid) == request.source_capability
  end

  defp sts_voice_authorized?(
         %State{
           speech_to_speech_capability: %{pid: pid, participant_id: participant_id},
           speech_to_speech_runtime: %{
             participant_id: runtime_participant_id,
             activation_id: activation_id
           }
         },
         request
       ) do
    participant_id == request.source_participant_id and
      runtime_participant_id == request.source_participant_id and
      activation_id == request.source_activation_id and
      pid == request.source_capability and
      is_pid(pid)
  end

  defp sts_voice_authorized?(_state, _request), do: false

  defp available_destination?(request, state) do
    id = request.destination_participant_id

    not MapSet.member?(state.participant_ids, id) or
      (state.pending_participant_transfer == nil and match?(%KeypadPress{}, request.trigger) and
         MapSet.member?(state.committed_departures, id))
  end

  defp transferable_destination?(%{kind: :agent}), do: true

  defp transferable_destination?(%{
         kind: :human,
         connection: %{service: :web, mode: :receive, admission: :transfer}
       }),
       do: true

  defp transferable_destination?(%{
         kind: :human,
         connection: %{service: service, mode: :dial, admission: :transfer}
       })
       when is_binary(service),
       do: true

  defp transferable_destination?(_destination), do: false
end
