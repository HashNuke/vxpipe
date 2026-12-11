defmodule Vxpipe.CallEngine.PlanStartup.EntryOpening do
  @moduledoc false

  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.Flow.CapabilitySelection
  alias Vxpipe.CallEngine.OpeningAudio.Settings
  alias Vxpipe.CallEngine.ResolvedCallPlan.OpeningAudio

  @opening_path ["participants", "__entry__", "opening"]

  def admission(%{participants: %{"__entry__" => %{opening: %OpeningAudio{}}}}),
    do: :closed

  def admission(_plan), do: :open

  def voice_path(%{opening_voice_path: path}) when is_list(path), do: path
  def voice_path(_entry), do: @opening_path

  def validate(nil), do: :ok
  def validate(%{opening: nil}), do: :ok

  def validate(%{opening: %OpeningAudio{type: :file_url, url: url}})
      when is_binary(url) and url != "", do: :ok

  def validate(%{opening: %OpeningAudio{type: :text, text: text}} = entry)
      when is_binary(text) and text != "" do
    case entry.capabilities.text_to_speech do
      %CapabilitySelection{} ->
        :ok

      _missing ->
        unsupported(
          voice_path(entry),
          "must select a text-to-speech voice for the opening audio"
        )
    end
  end

  def validate(_entry),
    do: unsupported(@opening_path, "must be a supported opening audio source")

  def voice_consumer(plan, options) do
    entry = Map.get(plan.participants, "__entry__")

    with :ok <- validate(entry), do: voice_for_opening(entry, options)
  end

  defp voice_for_opening(%{opening: %OpeningAudio{type: :text}} = entry, _options),
    do: {:ok, entry}

  defp voice_for_opening(%{opening: %OpeningAudio{type: :file_url}}, options) do
    case Keyword.get(options, :opening_audio) do
      %Settings{} -> {:ok, nil}
      _missing -> unsupported(@opening_path, "file opening audio is not configured")
    end
  end

  defp voice_for_opening(_silent, _options), do: {:ok, nil}

  defp unsupported(path, reason) do
    {:error,
     Error.new(:unsupported_call_plan, "The resolved call plan is not supported by this runtime.",
       details: %{"path" => path, "reason" => reason}
     )}
  end
end
