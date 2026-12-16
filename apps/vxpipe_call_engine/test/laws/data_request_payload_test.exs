defmodule Vxpipe.CallEngine.DataRequest.PayloadLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Webhook
  @moduletag :laws

  # The encoder measures the encoded body before copying it into a binary.
  laws "the complete encoded payload must fit within the transport budget" do
    law(limit(), expects: Webhook.fits?(262_144))
    law(overflow(), expects: not Webhook.fits?(262_145))
  end
end
