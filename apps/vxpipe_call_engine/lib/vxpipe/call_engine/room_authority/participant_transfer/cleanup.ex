defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Cleanup do
  @moduledoc false

  alias Vxpipe.CallEngine.{ParticipantSupervisor, RoomParticipantSupervisor}
  alias Vxpipe.CallEngine.RoomAuthority.{ParticipantLifecycle, Startup, State}

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.{
    HumanPreparation,
    Preparation,
    STSDestination
  }

  alias Vxpipe.CallEngine.Telephony.OutboundLegConnector
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  @spec discard(Preparation.t(), State.t()) :: :ok
  def discard(%Preparation{} = preparation, %State{} = state) do
    _ = Startup.discard_text_to_speech(preparation.text_to_speech, state)

    if preparation.speech_to_speech,
      do: STSDestination.discard(state, preparation.speech_to_speech)

    _ = ParticipantLifecycle.discard(preparation.participant, state)
    :ok
  end

  @spec discard(HumanPreparation.t(), State.t()) :: :ok
  def discard(%HumanPreparation{} = preparation, %State{} = state) do
    _ = Startup.discard_text_to_speech(preparation.text_to_speech, state)
    _ = ParticipantLifecycle.discard(preparation.participant, state)
    if preparation.outbound_leg, do: OutboundLegConnector.disconnect(preparation.outbound_leg)
    :ok
  end

  @doc """
  Discards the destination participant reserved by this attempt. Only the
  attempt's own generation is stopped; a later holder of the same ID is not.
  """
  @spec discard_destination(Request.t()) :: :ok
  def discard_destination(%Request{destination_generation: nil}), do: :ok

  def discard_destination(%Request{} = request) do
    participant =
      ParticipantSupervisor.ref(
        %{
          tenant_id: request.tenant_id,
          room_id: request.room_id,
          participant_id: request.destination_participant_id
        },
        request.destination_generation
      )

    _ = RoomParticipantSupervisor.stop_participant(request.incarnation_id, participant)
    :ok
  end
end
