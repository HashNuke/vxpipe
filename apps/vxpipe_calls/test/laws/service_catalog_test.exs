defmodule Vxpipe.Calls.ServiceCatalogLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.ServiceCatalog

  @moduletag :laws
  # The repository pins tenant ownership. OAuth grant evaluation precedes this projection.
  laws "authoring catalogs enforce inherited resource visibility" do
    law(hidden(), expects: not ServiceCatalog.inherited_visible?(true, false))
    law(authorized(), expects: ServiceCatalog.inherited_visible?(true, true))
    law(local(), expects: ServiceCatalog.inherited_visible?(false, false))
  end
end
