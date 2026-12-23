defmodule Vxpipe.Calls.PhonePlanTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.TelephonyPlanEncoding
  @moduletag :laws

  laws "only absent phone settings disappear from the stored plan" do
    law(legacy(),
      expects: TelephonyPlanEncoding.omit_unset(%{phone_handler: nil}, :phone_handler) == %{}
    )

    law(explicit(),
      expects:
        TelephonyPlanEncoding.omit_unset(%{phone_handler: %{}}, :phone_handler) == %{
          phone_handler: %{}
        }
    )

    law(staff(),
      expects:
        TelephonyPlanEncoding.omit_unset(%{ring_timeout_ms: 5000}, :ring_timeout_ms) == %{
          ring_timeout_ms: 5000
        }
    )
  end
end
