defmodule Vxpipe.CallEngine.DataRequest.CapacityLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.CallVariables.ExternalPatch
  @moduletag :laws

  # Request admission already owns a bounded slot. Check only new keys here.
  laws "the silent write budget cannot consume an admitted callback's slot" do
    law(reserved(), expects: ExternalPatch.capacity(:data_request, false) == :ok)
    law(full(), expects: ExternalPatch.capacity(:api, false) == {:error, :overloaded})
    law(room(), expects: ExternalPatch.capacity(:api, true) == :ok)
  end
end
