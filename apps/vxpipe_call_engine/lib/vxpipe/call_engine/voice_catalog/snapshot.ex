defmodule Vxpipe.CallEngine.VoiceCatalog.Snapshot do
  @moduledoc "Collects bounded normalized voice pages in a background job."
  alias Vxpipe.Providers.{
    ElevenLabs,
    Rime,
    Inworld,
    Mistral,
    Soniox,
    MiniMax,
    Cartesia,
    FishAudio
  }

  def policy("rime"), do: Rime.Voices.catalog_policy()
  def policy("elevenlabs"), do: ElevenLabs.Voices.catalog_policy()
  def policy("inworld"), do: Inworld.Voices.catalog_policy()
  def policy("soniox"), do: Soniox.Voices.catalog_policy()
  def policy("mistral"), do: Mistral.Voices.catalog_policy()
  def policy("minimax"), do: MiniMax.Voices.catalog_policy()
  def policy("cartesia"), do: Cartesia.Voices.catalog_policy()
  def policy("fish_audio"), do: FishAudio.Voices.catalog_policy()
  def policy(_), do: :static

  def fetch("rime", _, options), do: Rime.Voices.catalog(:all, options)

  def fetch("elevenlabs", payload, options),
    do: pages(ElevenLabs.Voices, %{model: :catalog}, payload, options)

  def fetch("minimax", payload, options), do: MiniMax.Voices.catalog(payload, options)
  def fetch("inworld", payload, options), do: pages(Inworld.Voices, %{}, payload, options)

  def fetch("mistral", payload, options),
    do: pages(Mistral.Voices, %{model: "voxtral-mini-tts-3-0"}, payload, options)

  def fetch("soniox", payload, options),
    do: pages(Soniox.Voices, %{model: "tts-rt-v2"}, payload, options)

  defp pages(adapter, scope, payload, options) do
    fetch_page = fn cursor ->
      adapter.list(scope, %{cursor: cursor, filters: %{}, search: ""}, payload, options)
    end

    collect(fetch_page, nil, MapSet.new(), [], 0)
  end

  defp collect(fetch, cursor, seen, acc, count) do
    with {:ok, page} <- fetch.(cursor) do
      count = count + length(page.voices)
      pages = [page.voices | acc]

      cond do
        count > 2000 ->
          :over_cap

        is_nil(page.nextCursor) ->
          {:ok, pages |> Enum.reverse() |> List.flatten() |> Enum.uniq_by(& &1.id)}

        MapSet.member?(seen, page.nextCursor) or MapSet.size(seen) >= 2000 ->
          {:error, :invalid_voice_catalog_response}

        true ->
          collect(fetch, page.nextCursor, MapSet.put(seen, page.nextCursor), pages, count)
      end
    end
  end
end
