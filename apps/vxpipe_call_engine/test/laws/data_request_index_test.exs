defmodule Vxpipe.CallEngine.DataRequest.IndexLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Index
  @moduletag :laws

  # The registry supplies one incarnation per ID. Equality covers the whole pin.
  laws "only the registered destination can resolve the incarnation" do
    law(changed(route), expects: Index.resolve(false, route) == {:error, :not_found})
    law(owned(), expects: Index.resolve(true, :incarnation) == {:ok, :incarnation})
  end
end
