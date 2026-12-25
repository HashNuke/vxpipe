defmodule Vxpipe.Gateway.HTTP.FlowWritesLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.HTTP.FlowWrites

  @moduletag :laws
  # The JSON boundary computes object presence and extra keys before backend dispatch.
  # Metadata (revision, participant renames and writer capability) has separate checks.
  laws "only a canonical definition object may reach a save" do
    law(canonical(), expects: FlowWrites.definition_allowed?(true, false))
    law(missing_or_malformed(), expects: not FlowWrites.definition_allowed?(false, false))
    law(legacy_only(), expects: not FlowWrites.definition_allowed?(false, true))
    law(mixed(), expects: not FlowWrites.definition_allowed?(true, true))
  end
end
