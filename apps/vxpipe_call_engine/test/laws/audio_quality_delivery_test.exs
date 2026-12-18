defmodule Vxpipe.CallEngine.AudioQualityDeliveryLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Archive.Subscriber
  @moduletag :laws

  # Each completion, crash or timeout consumes one attempt. OTP ordering,
  # deadlines and queue admission are covered by the subscriber tests.
  laws "a failing observation can retry once without changing ordinary history" do
    law(first(), expects: Subscriber.retry?(1, 2))
    law(exhausted(), expects: not Subscriber.retry?(2, 2))
    law(ordinary(), expects: Subscriber.retry?(2, :infinity))
  end
end
