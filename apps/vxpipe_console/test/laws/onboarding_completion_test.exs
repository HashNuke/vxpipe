defmodule Vxpipe.Console.OnboardingCompletionTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # The session and tenant are provisioned by the server. The page exposes a
  # single completion action, including when voice services are still missing.
  def dashboard?(ready, pending, _services), do: ready and not pending

  laws "onboarding can finish independently of optional setup" do
    law(empty(), expects: dashboard?(true, false, false))
    law(connected(), expects: dashboard?(true, false, true))
    law(provisioning(), expects: not dashboard?(false, false, true))
    law(submitting(), expects: not dashboard?(true, true, true))
  end
end
