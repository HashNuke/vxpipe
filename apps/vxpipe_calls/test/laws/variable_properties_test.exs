defmodule Vxpipe.Calls.VariablePropertiesLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.CallTimeline
  @moduletag :laws

  # The target index has already selected the permitted item by event ID.
  # An item with a reused ID must also match both source and revision.
  laws "a setter links only to its own visible update" do
    law(missing(), expects: CallTimeline.external_target(:api, 1, nil) == nil)

    law(mismatch(),
      expects: CallTimeline.external_target(:api, 1, {:data_request, 1, :item}) == nil
    )

    law(stale(), expects: CallTimeline.external_target(:api, 1, {:api, 2, :item}) == nil)

    law(current(),
      expects: CallTimeline.external_target(:data_request, 1, {:data_request, 1, :item}) == :item
    )
  end
end
