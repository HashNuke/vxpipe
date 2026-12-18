defmodule Vxpipe.CallEngine.SpeechToSpeech.OutputHoldLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.Output
  alias Vxpipe.Providers.Google.STSOutput
  @moduletag :laws

  # Given an active response and validated provider descriptor, the decision
  # concerns only the provider command. Controller tests cover sink and credits.
  laws "only a reversible hold may opt out of an engine-requested cancellation" do
    law(drain_hold(),
      expects: Output.request_interrupt?(:hold, %{descriptor: %{output_on_hold: :drain}}) == false
    )

    law(interrupt_hold(),
      expects:
        Output.request_interrupt?(:hold, %{descriptor: %{output_on_hold: :interrupt}}) == true
    )

    law(explicit(),
      expects:
        Output.request_interrupt?(:request_interrupt, %{descriptor: %{output_on_hold: :drain}}) ==
          true
    )

    law(default(), expects: Output.request_interrupt?(:request_interrupt, %{}) == true)

    law(omitted(),
      expects: Output.request_interrupt?(:hold, %{descriptor: %{output_on_hold: nil}}) == true
    )

    law(no_echo(), expects: Output.request_interrupt?(:provider_reported, %{}) == false)
  end

  # Distinct atoms model opaque turn references. A channel grant can change
  # before the wire boundary, so generation end alone cannot release the drain.
  laws "only the held wire can suppress media, until its model boundary" do
    law(stale_turn(),
      expects:
        STSOutput.drain_held(
          %{response_start?: true, responses: %{wire: :new}, draining_turn: nil},
          :old
        ) ==
          %{response_start?: true, responses: %{wire: :new}, draining_turn: nil}
    )

    law(audio(),
      expects: STSOutput.route_event(%{draining_turn: :old}, {:audio, :pcm}) == :discard
    )

    law(text(),
      expects:
        STSOutput.route_event(%{draining_turn: :old}, {:output_transcript, :text}) == :discard
    )

    law(generation(),
      expects:
        STSOutput.route_event(%{response_start?: true, draining_turn: :old}, :generation_complete) ==
          {:deliver, %{response_start?: true, draining_turn: :old}}
    )

    law(early_stop(),
      expects:
        STSOutput.route_event(
          %{
            response_start?: false,
            draining_turn: :old,
            output: %{turn_ref: :old, generation_done?: false}
          },
          :interrupted
        ) == :finish_drain
    )

    law(late_stop(),
      expects:
        STSOutput.route_event(
          %{
            response_start?: false,
            draining_turn: :old,
            output: %{turn_ref: :new, generation_done?: false}
          },
          :interrupted
        ) == :discard
    )

    law(boundary(),
      expects:
        STSOutput.route_event(%{draining_turn: :old}, {:turn_complete, :idle}) ==
          {:deliver, %{draining_turn: nil}}
    )

    law(next_turn(),
      expects:
        STSOutput.route_event(%{draining_turn: nil}, {:audio, :pcm}) ==
          {:deliver, %{draining_turn: nil}}
    )
  end
end
