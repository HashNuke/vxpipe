defmodule Vxpipe.Providers.MorseCode.DuplexSTSSession do
  @moduledoc """
  Credential-free local Morse duplex STS under the MorseCode provider namespace.

  Declares the GPT-Live duplex descriptor facts and shares the provider-neutral
  `Speech.Duplex.TurnInference` and `Speech.Duplex.OutputSegmenter` modules.
  """

  @behaviour Vxpipe.CallEngine.Speech.STSProvider

  alias Vxpipe.CallEngine.Provider.MorseCodeDuplex.Session, as: Native

  @impl true
  defdelegate models(), to: Native

  @impl true
  defdelegate configure(options), to: Native

  @impl true
  defdelegate start_link(options), to: Native

  @impl true
  defdelegate push_audio(pid, audio), to: Native

  @impl true
  defdelegate push_text(pid, reference, text), to: Native

  @impl true
  defdelegate submit_input(pid, context, operation), to: Native

  @impl true
  defdelegate input_activity(pid, boundary), to: Native

  @impl true
  defdelegate data_output_boundary(pid), to: Native

  @impl true
  defdelegate caller_input_idle?(pid), to: Native

  @impl true
  defdelegate input_quiescent?(pid), to: Native

  @impl true
  defdelegate set_input_hold(pid, held?), to: Native

  @impl true
  defdelegate append_history(pid, entry), to: Native

  @impl true
  defdelegate interrupt(pid, turn_ref), to: Native

  @impl true
  defdelegate close(pid), to: Native

  @doc "Emit the next `ms` of clock-paced output. The adapter owns the clock."
  defdelegate advance(pid, ms), to: Native

  @doc "Simulate one local session close when the test-only scripted-closes option is enabled."
  defdelegate script_close(pid, reason), to: Native
end
