defmodule Vxpipe.Console.SampleSurfaceTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # Within /admin/samples, the endpoint tests check the actual routes and Plug policies.
  # These inputs model POST, a known action and authorization for that action.
  def allowed?(post, known, authorized), do: post and known and authorized

  laws "the sample surface is limited to authorized API actions" do
    law(action(), expects: allowed?(true, true, true))
    law(page(), expects: not allowed?(false, true, true))
    law(unknown(), expects: not allowed?(true, false, true))
    law(denied(), expects: not allowed?(true, true, false))
  end
end
