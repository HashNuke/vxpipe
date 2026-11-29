defmodule Vxpipe.Providers.AssemblyAI.Voices do
  @moduledoc "Published language defaults from the AssemblyAI voice library."
  alias Vxpipe.CallEngine.VoiceCatalog.Query

  @defaults [
    {"aai-kyla", "Kyla", "English"},
    {"aai-antonioluis", "Antonio Luis", "Spanish"},
    {"aai-magdalena", "Magdalena", "German"},
    {"aai-giada", "Giada", "Italian"},
    {"aai-nelson", "Nelson", "Portuguese"},
    {"aai-donatien", "Donatien", "French"}
  ]
  @voices Enum.map(@defaults, fn {id, name, language} ->
            %{
              id: id,
              name: name,
              attributes: [%{key: "language", label: "Language", value: language}]
            }
          end)

  def filters do
    options = Enum.map(@defaults, fn {_, _, language} -> %{label: language, value: language} end)
    [%{type: "select", key: "language", label: "Language", options: options}]
  end

  def list(_, query, _, _), do: Query.page(@voices, query)

  def get(_, id, _, _) do
    {:ok, Enum.find(@voices, %{id: id, name: id, attributes: []}, &(&1.id == id))}
  end
end
