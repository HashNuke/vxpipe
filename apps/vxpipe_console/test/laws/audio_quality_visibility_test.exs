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

  # Pending includes a recent hangup with no first sample, or an unfinished stream.
  def reconcile?(terminal, pending, budget), do: terminal and pending and budget

  laws "only pending final samples can extend an inspection within its budget" do
    law(waiting(), expects: reconcile?(true, true, true))
    law(confirmed(), expects: not reconcile?(true, false, true))
    law(exhausted(), expects: not reconcile?(true, true, false))
    law(running(), expects: not reconcile?(false, true, true))
  end
end
