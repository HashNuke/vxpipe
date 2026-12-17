defmodule Vxpipe.CallEngine.SpeechToSpeech.OutputHoldLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.Output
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
    law(no_echo(), expects: Output.request_interrupt?(:provider_reported, %{}) == false)
  end
end
