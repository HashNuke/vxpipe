defmodule Vxpipe.CallEngine.Laws.TransferActivationTest do
  use ExUnit.Case
  use Lynx.Case

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.DestinationPreparer

  @moduletag :laws

  # Project the two records to the fields used after successful preparation.
  # Native agents lack a text activation. Text agents already carry the current ID.
  laws "agent destination generation" do
    law(native_agent(),
      expects:
        DestinationPreparer.bind_activation(%{activation_id: nil}, %{
          participant: %{activation_id: "return"}
        }) === %{activation_id: "return"}
    )

    law(text_agent(),
      expects:
        DestinationPreparer.bind_activation(%{activation_id: "return"}, %{
          participant: %{activation_id: "return"}
        }) === %{activation_id: "return"}
    )
  end
end
