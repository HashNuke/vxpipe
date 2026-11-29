defmodule Vxpipe.Providers.Sarvam.Voices do
  @moduledoc "Bulbul v4 Flash personas from https://docs.sarvam.ai/api/api-guides-tutorials/text-to-speech/voices (2026-11-29)."
  alias Vxpipe.CallEngine.VoiceCatalog.Query
  @external_resource Path.expand("../../../../priv/sarvam_bulbul_v4_flash.tsv", __DIR__)
  @voices (for line <- File.stream!(@external_resource) do
             [id, name, style] = line |> String.trim() |> String.split("\t")

             %{
               id: id,
               name: name,
               description: style,
               attributes: [%{key: "style", label: "Use case", value: style}]
             }
           end)
  @by_id Map.new(@voices, &{&1.id, &1})

  def filters, do: [%{key: "style", label: "Use case", type: "text"}]
  def valid?(id), do: Map.has_key?(@by_id, id)
  def list(%{model: "bulbul:v4-flash"}, query, _, _), do: Query.page(@voices, query)
  def get(%{model: "bulbul:v4-flash"}, id, _, _), do: {:ok, Map.get(@by_id, id)}
end
