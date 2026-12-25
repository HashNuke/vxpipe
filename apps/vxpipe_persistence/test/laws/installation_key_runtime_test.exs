defmodule Vxpipe.Persistence.InstallationKeyRuntimeLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.InstallationKeyRuntime
  @moduletag :laws

  # Each committed snapshot receives a unique generation from make_ref/0.
  laws "a delayed loader cannot supersede a newer snapshot" do
    law(stale(), expects: InstallationKeyRuntime.publish?(:before, :after) === false)
    law(fresh(), expects: InstallationKeyRuntime.publish?(:after, :after) === true)
  end
end
