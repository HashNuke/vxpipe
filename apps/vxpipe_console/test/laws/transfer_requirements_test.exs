defmodule Vxpipe.Console.TransferRequirementsLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # Model a single configured route by key. React tests cover list updates,
  # participant name rendering and serialization of the selected key.
  def required_after_removal?(selected, same_agent, same_target) do
    selected and not (same_agent and same_target)
  end

  laws "a transfer removal only clears the matching route" do
    law(removed(), expects: not required_after_removal?(true, true, true))
    law(other_destination(), expects: required_after_removal?(true, true, false))
    law(other_sender(), expects: required_after_removal?(true, false, true))
    law(unselected(), expects: not required_after_removal?(false, true, false))
  end
end
