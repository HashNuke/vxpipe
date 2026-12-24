defmodule Vxpipe.Console.CallObserverLawTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # Inputs represent current authority, not the result of initial socket admission.
  def notify?(session, access, matching), do: session and access and matching

  laws "only current authority and an exact subscription allow delivery" do
    law(valid(), expects: notify?(true, true, true))
    law(expired(access, scope), expects: not notify?(false, access, scope))
    law(revoked(), expects: not notify?(true, false, true))
    law(other(), expects: not notify?(true, true, false))
  end
end
