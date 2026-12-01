defmodule Vxpipe.CallEngine.Speech.CatalogLanguages do
  @moduledoc "Intersects provider metadata with each adapter's supported request values for authoring."
  alias Vxpipe.AgentRuntime.{ModelCatalog, ProviderCatalogRepository}
  alias Vxpipe.CallEngine.Speech.ModelLanguages

  def descriptor(
        kind,
        provider,
        model,
        repo \\ ModelCatalog.repository(),
        scheduler \\ scheduler()
      ) do
    describe(kind, provider, model, source(kind, provider, repo, scheduler))
  end

  def source(kind, provider, repo \\ ModelCatalog.repository(), scheduler \\ scheduler()) do
    if not is_nil(repo) and provider in ~w(deepgram elevenlabs soniox) and
         kind in [:tts, :sts, :stt] do
      case ProviderCatalogRepository.fetch(repo, "languages:" <> provider, 1) do
        {:ok, row} ->
          if scheduler && DateTime.diff(DateTime.utc_now(), row.checked_at) >= 86_400,
            do: scheduler.enqueue(provider)

          JSON.decode!(row.value)

        :miss ->
          live_page(scheduler, provider, kind)
      end
    else
      %{}
    end
  end

  def describe(kind, provider, model, source) do
    descriptor = ModelLanguages.descriptor(kind, provider, model)
    codes = Map.get(source, Atom.to_string(kind) <> ":" <> model) || Map.get(source, model)

    if descriptor && codes do
      supported = MapSet.new(codes, &String.downcase/1)

      %{
        descriptor
        | values: Enum.filter(descriptor.values, &MapSet.member?(supported, String.downcase(&1)))
      }
    else
      descriptor
    end
  end

  defp scheduler, do: Application.get_env(:vxpipe_call_engine, :language_catalog_scheduler)
  defp live_page(nil, _, _), do: %{}

  defp live_page(scheduler, provider, kind) do
    scheduler.enqueue(provider)

    case scheduler.live(provider, kind) do
      {:ok, source} -> source
      _ -> %{}
    end
  end
end
