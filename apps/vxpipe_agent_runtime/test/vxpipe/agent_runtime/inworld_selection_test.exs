defmodule Vxpipe.AgentRuntime.InworldSelectionTest do
  use ExUnit.Case, async: true

  test "rejects previously saved Inworld chat selections" do
    assert {:error, :invalid_provider_selection} =
             Vxpipe.AgentRuntime.ProviderSelection.translate("inworld", "openai/gpt-5", %{}, %{})
  end
end
