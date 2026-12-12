defmodule Vxpipe.CallEngine.RoomAuthority.ReadinessBinding do
  @moduledoc false

  alias Vxpipe.CallEngine.{
    AgentActivationSupervisor,
    CallVariables,
    ResolvedCallPlan,
    ParticipantCapabilitySupervisor,
    RoomRecording
  }

  alias Vxpipe.CallEngine.RoomAuthority.State

  @derive {Inspect, only: [:identity]}
  @enforce_keys [
    :identity,
    :owner,
    :policy_authority,
    :plan,
    :connections,
    :room,
    :participants,
    :options,
    :attempt
  ]
  defstruct @enforce_keys

  def options(options) do
    [
      recording: options |> Keyword.get(:recording, []) |> Keyword.take([:enabled, :targets]),
      archive?: Keyword.get(options, :archive_handoff) != nil,
      live_inspection?: Keyword.has_key?(options, :plan)
    ]
  end

  def capture(%State{startup: %{status: :preparing}}), do: {:error, :startup_preparing}

  def capture(%State{outgoing_admission: %{status: :pending}}),
    do: {:error, :startup_preparing}

  def capture(%State{participant_transfer_runtime: nil}), do: {:error, :unsupported_flow}

  def capture(%State{} = state) do
    plan = state.participant_transfer_runtime.plan

    identity = %{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      call_id: plan.call_id,
      incarnation_id: state.snapshot.incarnation_id
    }

    {:ok,
     %__MODULE__{
       identity: identity,
       owner: self(),
       policy_authority: state.media_policy_authority,
       plan: plan,
       connections:
         Map.new(state.connections, fn {id, connection} ->
           {id, connection_binding(id, connection, state)}
         end),
       room: room_bindings(state),
       participants: participant_bindings(plan, state),
       options: readiness_options(state),
       attempt: attempt(state.pending_participant_transfer)
     }}
  end

  defp readiness_options(
         %{entry_run: %{binding: {entry, _, _}}, pending_participant_transfer: nil} = state
       )
       when entry.keypad_actions != [] do
    plan = state.participant_transfer_runtime.plan
    fallback = Map.fetch!(plan.participants, plan.entry_receiver)

    if fallback.kind == :human do
      Keyword.put(state.readiness_options, :optional_participant_id, fallback.participant_id)
    else
      state.readiness_options
    end
  end

  defp readiness_options(state), do: state.readiness_options

  defp connection_binding(id, connection, state) do
    connection
    |> Map.take([:participant_id, :pid, :role, :admission, :transfer_attempt_id, :output_sink])
    |> Map.put(:speech_to_text, speech_binding(connection.speech_to_text))
    |> Map.put(
      :speech_to_speech,
      Enum.find_value(sts_bindings(state), fn
        %{connection_id: ^id} = binding -> Map.take(binding, [:pid, :ingress, :participant_id])
        _other -> nil
      end)
    )
  end

  defp speech_binding(nil), do: nil
  defp speech_binding(speech), do: Map.take(speech, [:capability, :ingress])

  defp room_bindings(state) do
    incarnation = state.snapshot.incarnation_id

    %{
      room_mixer: state.room_mixer,
      transcript_router: state.transcript_router,
      call_variables: CallVariables.whereis(incarnation),
      recording: RoomRecording.whereis(incarnation),
      archive: archive(state.archive_recorder.port),
      live_inspection: inspection(state.archive_recorder.port)
    }
  end

  defp archive(%{handoff: %{subscriber: subscriber}}), do: subscriber
  defp archive(_port), do: nil
  defp inspection(%{live_inspection_port: %{buffer: buffer}}), do: buffer
  defp inspection(_port), do: nil

  defp participant_bindings(plan, state) do
    Map.new(ResolvedCallPlan.room_participants(plan), fn {_key, participant} ->
      activation = activation_id(participant, state)

      model =
        if activation != nil,
          do: AgentActivationSupervisor.whereis_child(activation, :coordinator)

      {participant.participant_id,
       %{
         model_inference: model,
         text_to_speech:
           ParticipantCapabilitySupervisor.whereis_text_to_speech(
             state.snapshot.tenant_id,
             state.snapshot.room_id,
             participant.participant_id
           ),
         speech_to_speech:
           Enum.find_value(sts_bindings(state), fn binding ->
             if binding.participant_id == participant.participant_id, do: binding.pid
           end)
       }}
    end)
  end

  defp sts_bindings(state) do
    prepared =
      case state.pending_participant_transfer do
        %{handoff: %{stage: :recovering}} -> nil
        %{preparation: %{speech_to_speech: %{ready?: true} = binding}} -> binding
        _other -> nil
      end

    Enum.reject([prepared, state.speech_to_speech_capability], &is_nil/1)
  end

  defp activation_id(participant, state) do
    id = participant.participant_id

    case state do
      %{
        pending_participant_transfer: %{
          preparation: %{
            destination: %{participant: %{participant_id: ^id, activation_id: activation}}
          }
        }
      } ->
        activation

      %{text_capability: %{participant_id: ^id, activation_id: activation}} ->
        activation

      _other ->
        participant.activation_id
    end
  end

  defp attempt(%{handoff: %{stage: :recovering}}), do: nil
  defp attempt(%{attempt_id: id, deadline_ms: deadline}), do: %{id: id, deadline_ms: deadline}
  defp attempt(_pending), do: nil
end
