defmodule Vxpipe.Calls.DataDestinationsLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.DataDestinations
  @moduletag :laws

  # Each symbolic pin represents the entire publication scope and revision.
  laws "current destination approval requires the original pin" do
    law(same(), expects: DataDestinations.current({:ok, :first}, :first) == :ok)

    law(changed(),
      expects: DataDestinations.current({:ok, :second}, :first) == {:error, :revoked}
    )

    law(missing(),
      expects: DataDestinations.current({:error, :not_found}, :first) == {:error, :revoked}
    )

    law(unknown(), expects: DataDestinations.current(:outage, :first) == {:error, :unavailable})
  end
end
