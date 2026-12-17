defmodule Vxpipe.CallEngine.DataRequest.RecipientLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.CallVariables.ExternalPatch
  @moduletag :laws

  # Membership is frozen at admission, when the writer captures the readable sections.
  # Runtime tests cover the export, schema lookup and the protected decision owner.
  laws "a response may change only exported fields and its own protected decision" do
    law(hidden(declared, other),
      expects: not ExternalPatch.callback_field?(false, declared, other)
    )

    law(unknown(other), expects: not ExternalPatch.callback_field?(true, false, other))
    law(other_agent(), expects: not ExternalPatch.callback_field?(true, true, true))
    law(readable(), expects: ExternalPatch.callback_field?(true, true, false))
  end

  # The room supplies the active binding at the moment it serializes the write.
  # Each incarnation assigns one stable participant ID per flow key.
  laws "only the original binding may receive a response" do
    law(missing(), expects: not ExternalPatch.requester?(:intake, :first, nil))
    law(changed_key(), expects: not ExternalPatch.requester?(:intake, :first, {:billing, :first}))
    law(changed_id(), expects: not ExternalPatch.requester?(:intake, :first, {:intake, :second}))
    law(returning(), expects: ExternalPatch.requester?(:intake, :first, {:intake, :first}))
  end
end
