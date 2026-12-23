defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.TransferSound do
  @moduledoc "Choose a wait track or connection cue for each transfer listener."

  def play_for?(automatic, caller, mode), do: not automatic or (caller and mode == :wait)

  def asset_id(plan, request, participant, mode) do
    assets = plan.wait_sound_assets
    destination = Map.fetch!(plan.participants, request.destination_flow_key)

    slot =
      cond do
        destination.kind == :agent -> :transfer_to_agent
        participant == request.destination_participant_id -> :transfer_joining
        true -> :transfer_to_human
      end

    automatic =
      match?(
        %Vxpipe.CallEngine.EntryHandoff{attempt: token} when is_reference(token),
        request.trigger
      )

    cond do
      not play_for?(automatic, participant == request.caller_participant_id, mode) -> nil
      mode == :cue -> assets.connection_cue
      true -> Map.fetch!(assets.slots, slot)
    end
  end
end
