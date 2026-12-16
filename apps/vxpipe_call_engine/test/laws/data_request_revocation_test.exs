defmodule Vxpipe.CallEngine.RevocationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Revocation
  @moduletag :laws
  # The writer checks destination membership and exact caller attachment identity.
  laws "only the original caller and an active destination can settle or replay" do
    law(disabled(same), expects: Revocation.status(true, same) == {:error, :forbidden})
    law(replaced(), expects: Revocation.status(false, false) == {:error, :expired})
    law(current(), expects: Revocation.status(false, true) == :ok)
  end
end
