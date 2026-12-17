defmodule Vxpipe.Console.DataDestinationsEndpointLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Console.DataDestinationsController, as: Destinations
  @moduletag :laws

  # Session, authority and repository scope have already been checked.
  laws "only creation and rotation can reveal newly issued credentials" do
    law(create(), expects: Destinations.issuance(:create) == 201)
    law(rotate(), expects: Destinations.issuance(:rotate) == 200)
    law(inventory(), expects: Destinations.issuance(:list) == nil)
    law(disable(), expects: Destinations.issuance(:disable) == nil)
    law(verify(), expects: Destinations.issuance(:verification) == nil)
    law(rotate_signing(), expects: Destinations.issuance(:rotate_signing) == nil)
    law(retire(), expects: Destinations.issuance(:retire_signing) == nil)
  end
end
