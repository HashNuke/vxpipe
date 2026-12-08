defmodule Vxpipe.Calls.DemoSampleCapabilities do
  @moduledoc "Chooses connected credentials and models for the demo receptionist."

  alias Vxpipe.CallEngine.ModelCatalog

  @pipeline [:speech_to_text, :model_inference, :text_to_speech]

  def resolve(bindings, allow_platform?) do
    connected =
      bindings
      |> Vxpipe.Calls.ProviderVisibility.bindings()
      |> Enum.filter(&(&1.status == :connected))
      |> Enum.sort_by(
        &{&1.source == :platform, &1.provider != "deepgram", &1.provider, &1.name != &1.provider,
         &1.name}
      )

    catalog = ModelCatalog.catalog()

    allowed =
      if allow_platform?, do: connected, else: Enum.reject(connected, &(&1.source == :platform))

    case choose(allowed, catalog) do
      nil ->
        if choose(connected, catalog),
          do: {:error, :forbidden},
          else: {:error, :sample_prerequisites_missing}

      selections ->
        {:ok, selections}
    end
  end

  defp choose(bindings, catalog) do
    pipeline = Map.new(@pipeline, &{&1, select(&1, bindings, catalog)})

    if Enum.all?(Map.values(pipeline)) do
      pipeline
    else
      case select(:speech_to_speech, bindings, catalog) do
        nil -> nil
        selection -> %{speech_to_speech: selection}
      end
    end
  end

  defp select(kind, bindings, catalog) do
    models = Map.fetch!(catalog, Atom.to_string(kind))

    Enum.find_value(bindings, fn binding ->
      available = Map.get(models, binding.provider, [])

      if model = Enum.find(available, & &1.default) do
        selection(binding, model, kind)
      end
    end)
  end

  # Keep the published revision-one Deepgram selections stable when reinstalling.
  defp selection(%{provider: "deepgram"} = binding, _model, :speech_to_text) do
    %{
      provider: binding.provider,
      credential_name: binding.name,
      model: "flux-general-en",
      options: %{encoding: "opus", sample_rate: 48_000}
    }
  end

  defp selection(%{provider: "deepgram"} = binding, _model, :text_to_speech) do
    %{
      provider: binding.provider,
      credential_name: binding.name,
      model: "flux",
      options: %{voice: "haley"}
    }
  end

  defp selection(binding, model, kind) do
    base = %{provider: binding.provider, model: model.id, credential_name: binding.name}
    options = Map.get(model, :options, %{}) |> Map.merge(voice_option(Map.get(model, :voices)))

    if kind == :model_inference or options == %{},
      do: base,
      else: Map.put(base, :options, options)
  end

  defp voice_option(%{parameter: parameter, default: voice}) when is_binary(voice),
    do: %{parameter => voice}

  defp voice_option(%{parameter: parameter, values: values}) do
    case Enum.find(values, & &1.default) do
      nil -> %{}
      voice -> %{parameter => voice.id}
    end
  end

  defp voice_option(_), do: %{}
end
