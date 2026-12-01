defmodule Vxpipe.CallEngine.VoiceCatalog do
  @moduledoc "On-demand authoring catalogs. Callers must resolve and authorize credentials first."
  alias Vxpipe.CallEngine.ModelCatalog
  alias Vxpipe.CallEngine.VoiceCatalog.Query
  alias Vxpipe.Providers.ElevenLabs.Voices

  @preview_adapters [Vxpipe.Providers.Inworld.Voices, Vxpipe.Providers.Sarvam.Voices]

  def validate(scope, operation) do
    with {:ok, _, adapter} <- resolve(scope) do
      case operation do
        {:get, id} -> if valid_id?(adapter, id), do: :ok, else: {:error, :invalid_voice_query}
        _ -> :ok
      end
    end
  end

  def describe(scope) do
    with {:ok, model, adapter} <- resolve(scope) do
      {:ok,
       %{
         providerName: ModelCatalog.provider_name(scope.provider),
         modelName: model.name,
         search: adapter != Vxpipe.Providers.Soniox.Voices,
         filters: filters(adapter, scope)
       }
       |> Map.merge(if(adapter in @preview_adapters, do: %{preview: true}, else: %{}))}
    end
  end

  def list(scope, query, payload, options \\ []) do
    with {:ok, model, adapter} <- resolve(scope),
         {:ok, query} <- Query.parse(query, filters(adapter, scope)) do
      case adapter do
        :finite ->
          Query.page(
            Enum.map(model.voices.values, &Map.put(Map.take(&1, [:id, :name]), :attributes, [])),
            query
          )

        adapter ->
          adapter.list(scope, query, payload, options)
      end
    end
  end

  def get(scope, id, payload, options \\ []) do
    with {:ok, model, adapter} <- resolve(scope),
         true <- valid_id?(adapter, id) do
      case adapter do
        :finite ->
          {:ok,
           Enum.find_value(model.voices.values, fn voice ->
             if voice.id == id, do: Map.put(Map.take(voice, [:id, :name]), :attributes, [])
           end)}

        adapter ->
          adapter.get(scope, id, payload, options)
      end
    else
      false -> {:error, :invalid_voice_query}
      error -> error
    end
  end

  def preview(scope, id, payload, options) do
    with {:ok, _, adapter} when adapter in @preview_adapters <- resolve(scope),
         true <- Query.valid_id?(id) do
      adapter.preview(scope, id, payload, options)
    else
      _ -> {:error, :invalid_voice_query}
    end
  end

  defp resolve(%{provider: provider, capability: capability, model: id})
       when is_binary(provider) and is_binary(id) and
              capability in ["text_to_speech", "speech_to_speech"] do
    kind = if capability == "speech_to_speech", do: :sts, else: :tts

    with {:ok, speech} <- Vxpipe.Providers.Registry.resolve_capability(provider, kind),
         %{} = model <- Enum.find(speech.models(), &(&1.id == id)),
         {:ok, adapter} <- adapter(provider, capability, model) do
      {:ok, model, adapter}
    else
      _ -> {:error, :invalid_voice_scope}
    end
  end

  defp resolve(_), do: {:error, :invalid_voice_scope}
  defp adapter(_, _, %{voices: %{type: :list}}), do: {:ok, :finite}
  defp adapter("elevenlabs", _, _), do: {:ok, Voices}
  defp adapter("assemblyai", "text_to_speech", _), do: {:ok, Vxpipe.Providers.AssemblyAI.Voices}

  defp adapter("mistral", "text_to_speech", _), do: {:ok, Vxpipe.Providers.Mistral.Voices}

  defp adapter("minimax", "text_to_speech", _), do: {:ok, Vxpipe.Providers.MiniMax.Voices}
  defp adapter("cartesia", "text_to_speech", _), do: {:ok, Vxpipe.Providers.Cartesia.Voices}
  defp adapter("soniox", "text_to_speech", _), do: {:ok, Vxpipe.Providers.Soniox.Voices}
  defp adapter("inworld", "text_to_speech", _), do: {:ok, Vxpipe.Providers.Inworld.Voices}
  defp adapter("sarvam", "text_to_speech", _), do: {:ok, Vxpipe.Providers.Sarvam.Voices}
  defp adapter("fish_audio", "text_to_speech", _), do: {:ok, Vxpipe.Providers.FishAudio.Voices}
  defp adapter("rime", "text_to_speech", _), do: {:ok, Vxpipe.Providers.Rime.Voices}

  defp adapter(provider, _, _) when provider in ["google", "zenmux", "openai", "deepgram"],
    do: {:ok, Vxpipe.CallEngine.VoiceCatalog.NamedVoices}

  defp adapter(_, _, _), do: {:error, :invalid_voice_scope}

  defp valid_id?(Vxpipe.Providers.MiniMax.Voices, id),
    do: Vxpipe.Providers.MiniMax.TTS.valid_voice?(id)

  defp valid_id?(_, id), do: Query.valid_id?(id)
  defp filters(:finite, _scope), do: []
  defp filters(adapter, scope), do: Enum.map(adapter.filters(), &language_filter(&1, scope))

  # Language filters offer the model's documented languages as base codes.
  defp language_filter(%{type: "language"} = filter, scope) do
    kind = if scope.capability == "speech_to_speech", do: :sts, else: :tts

    case Vxpipe.CallEngine.Speech.CatalogLanguages.descriptor(kind, scope.provider, scope.model) do
      %{values: [_ | _] = values} ->
        codes = values |> Enum.map(&(&1 |> String.split("-", parts: 2) |> hd())) |> Enum.uniq()
        Map.put(filter, :options, Enum.map(codes, &%{value: &1, label: &1}))

      _ ->
        Map.put(filter, :options, [])
    end
  end

  defp language_filter(filter, _scope), do: filter
end
