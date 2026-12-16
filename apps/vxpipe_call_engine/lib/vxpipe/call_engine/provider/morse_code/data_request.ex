defmodule Vxpipe.CallEngine.Provider.MorseCode.DataRequest do
  @moduledoc "Deterministic local equivalents of the prompt's spoken request announcements."

  def announcement(%{"status" => "requested", "retry" => false}), do: {:ok, "CHECKING"}
  def announcement(%{"status" => "requested", "retry" => true}), do: {:ok, "RETRYING"}
  def announcement(_), do: :silent
end
