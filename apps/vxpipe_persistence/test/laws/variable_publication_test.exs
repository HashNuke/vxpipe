defmodule Vxpipe.Persistence.VariablePublicationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.CallDetailsVariablesProjection
  @moduletag :laws

  # Documents reaching this step already contain only authorized fields.
  laws "preserve old variable publications and expose only supplied response documents" do
    law(legacy(),
      expects:
        CallDetailsVariablesProjection.put_updates(%{"history" => []}, []) == %{"history" => []}
    )

    law(visible(),
      expects:
        CallDetailsVariablesProjection.put_updates(%{}, [:response, :edit]) == %{
          "updates" => [:response, :edit]
        }
    )
  end
end
