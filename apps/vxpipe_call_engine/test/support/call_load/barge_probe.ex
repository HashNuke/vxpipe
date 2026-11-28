defmodule Vxpipe.CallEngine.CallLoad.BargeProbe do
  @moduledoc "Classifies the LLM benchmark's caller injection against second-reply playback."

  defstruct [:playback_start, :playback_finish, :first_packet, :sink_interrupt]

  def check(nil, _finish), do: :ok
  def check(_packet, nil), do: :ok

  def check(packet, finish) when finish <= packet do
    raise "benchmark caller missed playback by #{packet - finish} ms"
  end

  def check(packet, finish) do
    raise "second playback finished #{finish - packet} ms after caller injection without interruption"
  end

  def report(probe, deferred_silence) do
    %{
      deferred_silence_bytes: deferred_silence,
      first_packet_after_playback_start_ms: probe.first_packet - probe.playback_start,
      sink_interrupt_after_first_packet_ms: probe.sink_interrupt - probe.first_packet
    }
  end
end
