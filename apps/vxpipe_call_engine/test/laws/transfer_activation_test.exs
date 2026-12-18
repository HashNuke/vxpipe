defmodule Vxpipe.CallEngine.Laws.TransferActivationTest do
  use ExUnit.Case
  use Lynx.Case

  @moduletag :laws

  # Model the recorder retaining the previous ID on a nil preparation.
  # Native agents have no text activation. The room test exercises MCP admission.
  def prepare(_text, destination), do: destination
  def commit(previous, nil), do: previous
  def commit(_, activation), do: activation

  laws "native agent re-entry" do
    law(current_activation(), expects: commit(:first, prepare(nil, :return)) === :return)
    law(retired_activation(), expects: commit(:first, prepare(nil, :return)) !== :first)
    law(text_agent(), expects: commit(:first, prepare(:return, :return)) === :return)
  end
end
