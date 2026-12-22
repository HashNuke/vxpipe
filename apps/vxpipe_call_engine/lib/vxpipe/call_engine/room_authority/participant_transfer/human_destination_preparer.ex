defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.HumanDestinationPreparer do
  @moduledoc false

  alias Vxpipe.CallEngine.Capability.TextToSpeech
  alias Vxpipe.CallEngine.PlanStartup
  alias Vxpipe.CallEngine.PlanStartup.HumanDestination
  alias Vxpipe.CallEngine.ResolvedCallPlan.Participant
  alias Vxpipe.CallEngine.RoomCapabilitySupervisor
  alias Vxpipe.CallEngine.RoomAuthority.{ParticipantLifecycle, Startup}
  alias Vxpipe.CallEngine.Telephony.{OutboundLegConnector, OutboundLegRequestResolver}

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.{HumanPreparation, Runtime}
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  @type failure_reason ::
          :caller_id_rejected
          | :destination_connection_unavailable
          | :destination_participant_unavailable
          | :destination_plan_unavailable
          | :destination_text_to_speech_unavailable

  @spec prepare(
          Request.t(),
          Runtime.t(),
          Participant.t(),
          integer()
        ) :: {:ok, HumanPreparation.t()} | {:error, failure_reason()}
  def prepare(
        %Request{} = request,
        %Runtime{} = runtime,
        %Participant{} = participant,
        deadline_ms
      )
      when is_integer(deadline_ms) do
    with {:ok, %HumanDestination{} = destination} <-
           PlanStartup.human_destination(runtime.plan, participant, runtime.startup_options),
         {:ok, voice} <- Runtime.destination_text_to_speech(runtime, participant),
         {:ok, prepared} <- prepare_participant(destination, request) do
      case prepare_voice_and_leg(runtime, request, participant, voice, deadline_ms, prepared) do
        {:ok, capability, leg} ->
          {:ok,
           %HumanPreparation{
             destination: destination,
             participant: prepared,
             outbound_leg: leg,
             text_to_speech: capability
           }}

        {:error, _reason} = error ->
          _ = ParticipantLifecycle.discard(prepared, request.incarnation_id)
          error
      end
    else
      {:error, %Vxpipe.CallEngine.Error{}} -> {:error, :destination_plan_unavailable}
      {:error, reason} -> {:error, reason}
    end
  end

  defp prepare_participant(destination, request) do
    case ParticipantLifecycle.prepare(destination.command, request.incarnation_id,
           generation: request.destination_generation
         ) do
      {:ok, participant} -> {:ok, participant}
      {:error, _reason} -> {:error, :destination_participant_unavailable}
    end
  end

  defp prepare_voice_and_leg(runtime, request, participant, voice, deadline_ms, prepared) do
    owner = Keyword.fetch!(runtime.startup_options, :owner)
    incarnation_id = request.incarnation_id

    with {:ok, capability} <-
           Startup.prepare_text_to_speech(
             voice,
             participant.participant_id,
             incarnation_id,
             owner,
             prepared.participant_supervisor
           ) do
      with :ok <- await_text_to_speech(capability, request, deadline_ms),
           {:ok, leg} <- prepare_connection(runtime, participant, incarnation_id, deadline_ms) do
        {:ok, capability, leg}
      end
    else
      {:error, _reason} -> {:error, :destination_text_to_speech_unavailable}
    end
  end

  defp await_text_to_speech(text_to_speech, request, deadline_ms) do
    case TextToSpeech.readiness(text_to_speech.pid) do
      {:ok, _resource, :ready} ->
        :ok

      {:ok, resource, :preparing} ->
        await_text_to_speech_resource(resource, request, deadline_ms)

      _failed ->
        {:error, :destination_text_to_speech_unavailable}
    end
  end

  defp await_text_to_speech_resource(resource, request, deadline_ms) do
    options = [
      owner: self(),
      attempt_id: (request.tool_call_id || request.command_id) <> ":private-text-to-speech",
      deadline_ms: deadline_ms,
      resources: [resource]
    ]

    case RoomCapabilitySupervisor.start_readiness(request.incarnation_id, options) do
      {:ok, collector} ->
        try do
          await_collector(collector, deadline_ms)
        after
          _ = RoomCapabilitySupervisor.stop_capability(request.incarnation_id, collector)
        end

      {:error, _reason} ->
        {:error, :destination_text_to_speech_unavailable}
    end
  end

  defp await_collector(collector, deadline_ms) do
    receive do
      {:vxpipe_readiness_changed, ^collector, %{status: :ready}} ->
        :ok

      {:vxpipe_readiness_changed, ^collector, %{status: :failed}} ->
        {:error, :destination_text_to_speech_unavailable}

      {:vxpipe_readiness_changed, ^collector, _preparing} ->
        await_collector(collector, deadline_ms)
    after
      remaining(deadline_ms) ->
        {:error, :destination_text_to_speech_unavailable}
    end
  end

  defp prepare_connection(
         _runtime,
         %Participant{connection: %{service: :web}},
         _incarnation_id,
         _deadline_ms
       ) do
    {:ok, nil}
  end

  defp prepare_connection(runtime, participant, incarnation_id, deadline_ms) do
    remaining_ms = remaining(deadline_ms)

    with true <- remaining_ms > 0,
         {:ok, request} <-
           OutboundLegRequestResolver.resolve(runtime.plan, participant, incarnation_id) do
      case OutboundLegConnector.connect(
             Keyword.get(runtime.startup_options, :outbound_leg_connector),
             %{request | room_owner: Keyword.fetch!(runtime.startup_options, :owner)},
             remaining_ms
           ) do
        {:ok, leg} -> {:ok, leg}
        {:error, :caller_id_rejected} = rejection -> rejection
        {:error, _reason} -> {:error, :destination_connection_unavailable}
      end
    else
      _unavailable -> {:error, :destination_connection_unavailable}
    end
  end

  defp remaining(deadline_ms),
    do: max(deadline_ms - System.monotonic_time(:millisecond), 0)
end
