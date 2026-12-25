defmodule Vxpipe.Console.OnboardingCompletionTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # The browser observes one successful directory response. Empty searches,
  # assigned-only views and named setup must never provision a Demo tenant.
  def prepare_demo?(authorized, all, unfiltered, empty, named),
    do: authorized and all and unfiltered and empty and not named

  laws "only an empty installation starts Demo automatically" do
    law(fresh(), expects: prepare_demo?(true, true, true, true, false))
    law(search(), expects: not prepare_demo?(true, true, false, true, false))
    law(member(), expects: not prepare_demo?(false, true, true, true, false))
    law(assigned(), expects: not prepare_demo?(true, false, true, true, false))
    law(existing(), expects: not prepare_demo?(true, true, true, false, false))
    law(named(), expects: not prepare_demo?(true, true, true, true, true))
  end

  # The session and tenant are provisioned by the server. The page exposes a
  # single completion action, including when voice services are still missing.
  def dashboard?(ready, pending, endpoint, on_mcp),
    do: ready and not pending and (not endpoint or on_mcp)

  laws "onboarding can finish independently of optional setup" do
    law(no_endpoint(), expects: dashboard?(true, false, false, false))
    law(services(), expects: not dashboard?(true, false, true, false))
    law(mcp(), expects: dashboard?(true, false, true, true))
    law(provisioning(), expects: not dashboard?(false, false, true, true))
    law(submitting(), expects: not dashboard?(true, true, true, true))
  end

  # The page switches steps locally. Neither step requires an MCP grant.
  def switch_step?(ready, pending, endpoint, _on_mcp),
    do: ready and not pending and endpoint

  laws "optional MCP setup permits returning to services and locks during exit" do
    law(enter(), expects: switch_step?(true, false, true, false))
    law(back(), expects: switch_step?(true, false, true, true))
    law(no_endpoint(step), expects: not switch_step?(true, false, false, step))
    law(opening(step), expects: not switch_step?(true, true, true, step))
    law(waiting(step), expects: not switch_step?(false, false, true, step))
  end

  # Endpoint tests bind this model to both the product and admin API prefixes.
  def allowed?(prepare, complete, _install), do: prepare or complete

  laws "the only onboarding actions are prepare and complete" do
    law(prepare(), expects: allowed?(true, false, false))
    law(complete(), expects: allowed?(false, true, false))
    law(install(), expects: not allowed?(false, false, true))
    law(unknown(), expects: not allowed?(false, false, false))
  end

  def setup?(enabled, resolved), do: enabled and resolved

  laws "only a resolved enabled OAuth resource is offered" do
    law(disabled(), expects: not setup?(false, true))
    law(unresolved(), expects: not setup?(true, false))
    law(available(), expects: setup?(true, true))
  end
end
