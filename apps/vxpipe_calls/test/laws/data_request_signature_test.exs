defmodule Vxpipe.Calls.DataRequestSignatureLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.DataRequestSignature
  @moduletag :laws

  # The repository supplies the active keys in order. Runtime vectors
  # independently verify the signed octets and the exact headers.
  laws "a delivery must use a current key with at most one rotating predecessor" do
    law(unsigned(), expects: not DataRequestSignature.supported?(0))
    law(current(), expects: DataRequestSignature.supported?(1))
    law(overlap(), expects: DataRequestSignature.supported?(2))
    law(stale(), expects: not DataRequestSignature.supported?(3))
  end
end
