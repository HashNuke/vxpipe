defmodule Vxpipe.CallEngine.DataRequest.HostedLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Providers.ElevenLabs.Realtime
  alias Vxpipe.Providers.ElevenLabs.RealtimeInput
  @moduletag :laws

  # These bounds apply only with no active caller, tool or model work.
  laws "a buffered signal defers while VAD can classify it, with a finite noise guard" do
    law(recent(), expects: RealtimeInput.elapsed?(999, 2999) == false)
    law(silence(), expects: RealtimeInput.elapsed?(1000, 1000) == true)
    law(noise(), expects: RealtimeInput.elapsed?(0, 3000) == true)
  end

  # Only the trusted command type selects the item role. Hosted transport
  # tests check actual events and that user text cannot supply this role.
  laws "typed caller text and host data never share a conversation role" do
    law(engine(), expects: Realtime.input_role(:platform_event) == "system")
    law(caller(), expects: Realtime.input_role(:text) == "user")
  end
end
