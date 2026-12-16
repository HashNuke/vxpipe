defmodule Vxpipe.Console.VariableActivityLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Console.CallInspectionPresenter
  @moduletag :laws

  # The private projection selects only the two trusted external sources.
  laws "a response has its own identity in the conversation", options: [maxRecDepth: 2048] do
    law(response(),
      expects: CallInspectionPresenter.update_label(:response) == "Data request response"
    )

    law(clear(),
      expects: CallInspectionPresenter.update_label(:cleared) == "Data request decision cleared"
    )

    law(ordinary(), expects: CallInspectionPresenter.update_label(:api) == "API update")
  end
end
