defmodule Vxpipe.Console.AudioQualityVisibilityTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # Inputs model call ID equality, a nonempty leg list and the resolved filter.
  # React tests exercise those inputs and the selected tab on rerender.
  def visible?(same_call, has_legs, show) do
    same_call and has_legs and show
  end

  laws "Audio Quality belongs to the displayed call" do
    law(available(), expects: visible?(true, true, true))
    law(stale(), expects: not visible?(false, true, true))
    law(empty(), expects: not visible?(true, false, true))
    law(hidden(), expects: not visible?(true, true, false))
  end
end
