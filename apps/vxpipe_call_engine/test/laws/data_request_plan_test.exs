defmodule Vxpipe.CallEngine.DataRequest.PlanLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Plan
  @moduletag :laws
  # Model the presence of validated resolved selections, after inheritance.
  laws "a requester needs exactly one complete voice path" do
    law(llm(), expects: Plan.voice?(:llm, true, true, false))
    law(no_model(), expects: not Plan.voice?(:llm, false, true, false))
    law(no_voice(), expects: not Plan.voice?(:llm, true, false, false))
    law(native(), expects: Plan.voice?(:speech_to_speech, false, false, true))
    law(no_native(), expects: not Plan.voice?(:speech_to_speech, false, false, false))
    law(mixed(), expects: not Plan.voice?(:speech_to_speech, true, true, true))
  end

  # Publication lookup supplies an integer version distinct from the draft revision.
  laws "only published revisions have authority" do
    law(unpublished(), expects: not Plan.positive?(0))
    law(unknown(), expects: not Plan.positive?(nil))
    law(first(), expects: Plan.positive?(1))
  end
end
