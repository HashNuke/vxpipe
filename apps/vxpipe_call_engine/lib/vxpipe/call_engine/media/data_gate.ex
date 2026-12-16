defmodule Vxpipe.CallEngine.Media.DataGate do
  @moduledoc """
  Fences caller media captured while the agent is waiting on a lookup.
  Keep a separate cutoff so releasing a wait can never open a transfer
  or policy hold. Captured frames use the ingress monotonic clock.
  """
  defstruct [:id, :cutoff]

  def change(gate, id, :begin, _now), do: %{gate | id: id}
  def change(%{id: id} = gate, id, :end, now), do: %{gate | id: nil, cutoff: now}
  def change(gate, _, _, _), do: gate

  def held?(%{id: id}, _) when not is_nil(id), do: true
  def held?(%{cutoff: nil}, _), do: false
  def held?(%{cutoff: cutoff}, captured), do: captured <= cutoff

  # Keep the recognizer clock running so that speech already in flight
  # before the hold can reach its endpoint. Late frames after release
  # must not inject gaps into the next utterance.
  def recognizer(%{id: nil} = gate, captured, _timing_slot?),
    do: if(held?(gate, captured), do: :drop, else: :pass)

  # Spare timing packets must never build a backlog ahead of real speech.
  def recognizer(_held, _captured, true), do: :silence
  def recognizer(_held, _captured, false), do: :drop

  def silence(frame) do
    %{
      frame
      | payload: silence(frame.codec, frame.payload),
        activity_pcm: mute_pcm(frame.activity_pcm)
    }
  end

  defp silence(:opus, payload), do: Vxpipe.CallEngine.Media.OpusSilence.replace(payload)
  defp silence(:linear16, payload), do: :binary.copy(<<0>>, byte_size(payload))

  defp mute_pcm(nil), do: nil
  defp mute_pcm(pcm), do: %{pcm | payload: silence(:linear16, pcm.payload)}
end
