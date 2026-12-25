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

  def follow?(observer, bottom, latest), do: observer and bottom and latest

  laws "only an observer already at the bottom follows the latest page" do
    law(follows(), expects: follow?(true, true, true))
    law(reading(), expects: not follow?(true, false, true))
    law(previous(), expects: not follow?(true, true, false))
    law(attached(), expects: not follow?(false, true, true))
  end

  def speaking?(running, delivering, fresh), do: running and delivering and fresh

  laws "delivery and a fresh running snapshot are necessary for speech" do
    law(current(), expects: speaking?(true, true, true))
    law(stale(), expects: not speaking?(true, true, false))
    law(generated(), expects: not speaking?(true, false, true))
    law(terminal(), expects: not speaking?(false, true, true))
  end
end
