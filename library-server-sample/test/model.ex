defmodule Library.Model do
  def message(200, :queued), do: :updated
  def message(200, :superseded), do: :withdrawn
  def message(202, :committed), do: :pending
  def message(_, _), do: :failed
end
