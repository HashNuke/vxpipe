defmodule Vxpipe.Calls.DataRequestResponsesLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.DataRequestResponses
  @moduletag :laws

  # The room owns reservations. The store can lag it, including after a lost
  # acknowledgement. Symbols stand for distinct canonical digests.
  laws "only a request without either receipt can submit a write" do
    law(fresh(), expects: DataRequestResponses.resolve(nil, nil, :a) == {:ok, :apply})

    law(reserved(),
      expects: DataRequestResponses.resolve(nil, {:a, :failure}, :a) == {:ok, {:replay, :failure}}
    )

    law(stored(),
      expects:
        DataRequestResponses.resolve(:a, {:a, :committed}, :a) == {:ok, {:replay, :committed}}
    )

    law(unavailable(),
      expects: DataRequestResponses.resolve(:a, nil, :a) == {:error, :unavailable}
    )

    law(conflict(),
      expects: DataRequestResponses.resolve(:b, {:a, :failure}, :a) == {:error, :conflict}
    )

    law(early(),
      expects: DataRequestResponses.resolve(nil, {:b, :failure}, :a) == {:error, :conflict}
    )
  end
end
