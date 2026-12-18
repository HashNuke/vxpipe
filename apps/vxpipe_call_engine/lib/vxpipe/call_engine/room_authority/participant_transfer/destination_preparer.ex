defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.DestinationPreparer do
  @moduledoc false

  alias Vxpipe.CallEngine.PlanStartup
  alias Vxpipe.CallEngine.PlanStartup.AgentDestination
  alias Vxpipe.CallEngine.ResolvedCallPlan.Participant
  alias Vxpipe.CallEngine.RoomAuthority.{ParticipantLifecycle, ParticipantPreparation, Startup}

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.{
    HumanDestinationPreparer,
    HumanPreparation,
    Preparation,
    Runtime
  }

  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  @type failure_reason ::
          :destination_participant_unavailable
          | :destination_plan_unavailable
          | :destination_connection_unavailable
          | :destination_text_to_speech_unavailable

  @spec prepare(
          Request.t(),
          Runtime.t(),
          Participant.t(),
          boolean(),
          integer()
        ) ::
          {:ok, Preparation.t() | HumanPreparation.t()} | {:error, failure_reason()}
  def prepare(
        %Request{} = request,
        %Runtime{} = runtime,
        %Participant{} = participant,
        first_activation?,
        deadline_ms
      )
      when is_boolean(first_activation?) and is_integer(deadline_ms) do
    case participant.kind do
      :agent ->
        prepare_agent(
          request,
          runtime,
          participant,
          first_activation?,
          deadline_ms
        )

      :human ->
        HumanDestinationPreparer.prepare(
          request,
          runtime,
          participant,
          deadline_ms
        )
    end
  end

  defp prepare_agent(
         request,
         runtime,
         participant,
         first_activation?,
         deadline_ms
       ) do
    options = Keyword.put(runtime.startup_options, :mcp_initialization_deadline, deadline_ms)

    case PlanStartup.agent_destination(runtime.plan, participant, options) do
      {:ok, %AgentDestination{} = destination} ->
        prepare_participant(request, runtime, destination, first_activation?)

      {:error, _reason} ->
        {:error, :destination_plan_unavailable}
    end
  end

  defp prepare_participant(request, runtime, destination, first_activation?) do
    case ParticipantLifecycle.prepare(
           destination.command,
           request.incarnation_id,
           agent_activation: destination.agent_activation,
           generation: request.destination_generation
         ) do
      {:ok, %ParticipantPreparation{} = participant} ->
        participant = bind_activation(participant, destination)

        prepare_text_to_speech(
          request,
          runtime,
          destination,
          participant,
          first_activation?
        )

      {:error, _reason} ->
        {:error, :destination_participant_unavailable}
    end
  end

  # Bind every agent destination's current generation. Text agents already carry
  # this ID, but native agents prepare without one, including on return visits.
  @doc false
  def bind_activation(participant, %{participant: %{activation_id: id}}) do
    %{participant | activation_id: id}
  end

  defp prepare_text_to_speech(
         request,
         runtime,
         destination,
         participant,
         first_activation?
       ) do
    owner = Keyword.fetch!(runtime.startup_options, :owner)

    case Startup.prepare_text_to_speech(
           destination.text_to_speech,
           destination.participant.participant_id,
           request.incarnation_id,
           owner,
           participant.participant_supervisor
         ) do
      {:ok, text_to_speech} ->
        {:ok,
         %Preparation{
           destination: destination,
           participant: participant,
           text_to_speech: text_to_speech,
           first_activation?: first_activation?
         }}

      {:error, _reason} ->
        _ = ParticipantLifecycle.discard(participant, request.incarnation_id)
        {:error, :destination_text_to_speech_unavailable}
    end
  end
end
