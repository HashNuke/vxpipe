defmodule Vxpipe.CallEngine.DataRequest.RecipientLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.CallVariables.ExternalPatch
  @moduletag :laws

  # The room supplies the active binding at the moment it serializes the write.
  # Each incarnation assigns one stable participant ID per flow key.
  laws "only the original binding may receive a response" do
    law(missing(), expects: not ExternalPatch.requester?(:intake, :first, nil))
    law(changed_key(), expects: not ExternalPatch.requester?(:intake, :first, {:billing, :first}))
    law(changed_id(), expects: not ExternalPatch.requester?(:intake, :first, {:intake, :second}))
    law(returning(), expects: ExternalPatch.requester?(:intake, :first, {:intake, :first}))
  end
end
