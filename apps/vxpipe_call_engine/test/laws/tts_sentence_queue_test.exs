defmodule Vxpipe.CallEngine.TTSSentenceQueueTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.CallEngine.Capability.TextToSpeech
  @moduletag :laws

  # One sentence already playing. The runtime test checks ordering and cancellation.
  laws "bounded default admits a six-sentence turn and refuses a tenth sentence" do
    law(sixth(), expects: 4 < TextToSpeech.default_maximum_requests())
    law(tenth(), expects: 8 >= TextToSpeech.default_maximum_requests())
  end
end
