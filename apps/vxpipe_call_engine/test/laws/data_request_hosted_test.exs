defmodule Vxpipe.CallEngine.DataRequest.HostedLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Providers.ElevenLabs.Realtime
  alias Vxpipe.CallEngine.Speech.InputSignal
  alias Vxpipe.Providers.Google.STSResumption
  @moduletag :laws

  laws "background audio cannot turn active model work into an idle completion" do
    law(busy(), expects: STSResumption.settled?(:in_progress, true) == false)
    law(action(), expects: STSResumption.settled?(:requires_action, true) == false)
    law(starting(), expects: STSResumption.settled?(:idle, false) == false)
    law(finished(), expects: STSResumption.settled?(:idle, true) == true)
  end

  # The capability has already settled its selected caller source. A second,
  # late transcript still belongs to the old turn, even after its model reply.
  laws "only a live caller blocks an otherwise settled same-origin event" do
    law(active(), expects: STSResumption.platform_caller_idle?(%{ended?: false}) == false)
    law(late(), expects: STSResumption.platform_caller_idle?(%{ended?: true}) == true)
    law(quiet(), expects: STSResumption.platform_caller_idle?(nil) == true)
  end

  # These bounds apply only with no active caller, tool or model work.
  laws "a buffered signal defers while VAD can classify it, with a finite noise guard" do
    law(recent(), expects: InputSignal.elapsed?(999, 2999) == false)
    law(silence(), expects: InputSignal.elapsed?(1000, 1000) == true)
    law(noise(), expects: InputSignal.elapsed?(0, 3000) == true)
  end

  # Only the trusted command type selects the item role. Hosted transport
  # tests check actual events and that user text cannot supply this role.
  laws "typed caller text and host data never share a conversation role" do
    law(engine(), expects: Realtime.input_role(:platform_event) == "system")
    law(caller(), expects: Realtime.input_role(:text) == "user")
  end
end
