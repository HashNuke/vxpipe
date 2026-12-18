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

  # Endpoint tests bind this model to both the product and admin API prefixes.
  def allowed?(prepare, complete, _install), do: prepare or complete

  laws "the only onboarding actions are prepare and complete" do
    law(prepare(), expects: allowed?(true, false, false))
    law(complete(), expects: allowed?(false, true, false))
    law(install(), expects: not allowed?(false, false, true))
    law(unknown(), expects: not allowed?(false, false, false))
  end
end
