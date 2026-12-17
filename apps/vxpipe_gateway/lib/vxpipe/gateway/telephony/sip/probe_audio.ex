defmodule Vxpipe.Gateway.Telephony.SIP.ProbeAudio do
  @moduledoc "Observe authenticated caller PCMU and only successfully handed off direct playout."
  alias Vxpipe.CallEngine.Diagnostics.ProbeCapture
  alias Vxpipe.Gateway.Telephony.SourceEpoch

  def received(%{provider: :asterisk} = binding, gate, current, epoch, packet, rtp) do
    if eligible?(SourceEpoch.held?(gate), current == epoch) do
      frame =
        binding
        |> Map.take([:tenant_id, :room_id, :incarnation_id, :participant_id])
        |> Map.merge(%{
          source_epoch: epoch,
          connection_id: binding.client_state_leg_id,
          codec: :pcmu,
          channels: 1,
          sample_rate: 8000,
          payload: packet.payload,
          sequence_number: rem(packet.sequence_number, 65536),
          timestamp: rem(rtp.timestamp, 4_294_967_296)
        })

      ProbeCapture.offer(:caller_rtp, frame)
    end
  end

  def received(_, _, _, _, _, _), do: :ignored

  def eligible?(false, true), do: true
  def eligible?(_, _), do: false

  def advance(%{provider: :asterisk} = binding, old, next),
    do: ProbeCapture.advance(binding, binding.client_state_leg_id, old, next)

  def advance(_, _, _), do: :ignored

  def sent(%{provider: :asterisk} = binding, reference, raw, :ok) when is_reference(reference) do
    with {:ok, packet} <- ExRTP.Packet.decode(raw),
         do: ProbeCapture.sent_sip(binding, reference, packet)
  end

  def sent(_, _, _, _), do: :ignored
end
