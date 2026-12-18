defmodule Library.Model do
  def book?(true, true), do: true
  def book?(_, _), do: false

  def open?(true, true), do: true
  def open?(_, _), do: false

  def message(200, :queued), do: :updated
  def message(200, :superseded), do: :withdrawn
  def message(202, :committed), do: :pending
  def message(_, _), do: :failed
end
