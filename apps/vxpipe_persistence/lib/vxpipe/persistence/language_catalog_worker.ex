defmodule Vxpipe.Persistence.LanguageCatalogWorker do
  @moduledoc "Refreshes public speech language metadata using the named platform catalog binding."
  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 4,
    unique: [period: :infinity, states: :incomplete]

  alias Vxpipe.CallEngine.VoiceCatalog.HTTP
  alias Vxpipe.Calls.ProviderCredentials
  alias Vxpipe.Persistence.{ProviderCatalogStore, Repo}
  alias Vxpipe.Providers.Soniox

  def enqueue(provider), do: Oban.insert(Vxpipe.Persistence.Jobs, new(%{provider: provider}))

  @impl true
  def perform(%{args: %{"provider" => provider}})
      when provider in ~w(deepgram elevenlabs soniox) do
    with {:ok, payload} <- credential(provider),
         {:ok, bodies} <- fetch(provider, payload) do
      store(Repo, provider, bodies)
    else
      {:error, :provider_credential_not_found} -> save(Repo, provider, %{})
      {:error, :voice_catalog_rate_limited} -> {:snooze, 300}
      _ -> {:error, :language_catalog_unavailable}
    end
  end

  defp credential("deepgram"), do: {:ok, %{}}

  defp credential(provider) do
    name = Application.get_env(:vxpipe_persistence, :catalog_credential_name, "catalog")

    with {:ok, resolved} <- ProviderCredentials.resolve(:platform, provider, name),
         do: {:ok, resolved.payload}
  end

  defp fetch("deepgram", _), do: one("https://api.deepgram.com/v1/models", [])

  defp fetch("elevenlabs", payload),
    do: one("https://api.elevenlabs.io/v1/models", [{"xi-api-key", payload["api_key"]}])

  defp fetch("soniox", payload) do
    headers = [{"authorization", "Bearer " <> payload["api_key"]}]

    with {:ok, endpoints} <- Soniox.endpoints(payload["region"]),
         {:ok, stt} <- HTTP.get(endpoints.rest <> "/v1/models", headers, %{}, []),
         {:ok, tts} <- HTTP.get(endpoints.rest <> "/v1/tts-models", headers, %{}, []) do
      {:ok, [stt, tts]}
    end
  end

  def live(provider, kind) do
    with {:ok, payload} <- credential(provider),
         {:ok, bodies} <- live_page(provider, kind, payload),
         do: normalize(provider, bodies)
  end

  defp live_page("soniox", kind, payload) do
    path = if kind == :stt, do: "/v1/models", else: "/v1/tts-models"

    with {:ok, endpoints} <- Soniox.endpoints(payload["region"]),
         do: one(endpoints.rest <> path, [{"authorization", "Bearer " <> payload["api_key"]}])
  end

  defp live_page(provider, _, payload), do: fetch(provider, payload)

  defp one(url, headers) do
    with {:ok, body} <- HTTP.get(url, headers, %{}, []), do: {:ok, [body]}
  end

  def store(repo, provider, bodies) do
    with {:ok, normalized} <- normalize(provider, bodies), do: save(repo, provider, normalized)
  end

  defp normalize(provider, bodies) do
    entries = Enum.flat_map(bodies, &models(provider, &1))
    catalog = Enum.group_by(entries, &elem(&1, 0), &elem(&1, 1))

    normalized =
      Map.new(catalog, fn {key, values} ->
        {key, values |> List.flatten() |> Enum.uniq() |> Enum.sort()}
      end)

    {:ok, normalized}
  rescue
    _ -> {:error, :invalid_language_catalog}
  end

  defp save(repo, provider, data),
    do:
      ProviderCatalogStore.put(
        repo,
        "languages:" <> provider,
        1,
        JSON.encode!(data),
        DateTime.utc_now()
      )

  defp models("deepgram", body) do
    for kind <- ~w(stt tts), row <- Map.fetch!(body, kind) do
      {kind <> ":" <> Map.fetch!(row, "canonical_name"), codes(row, nil)}
    end
  end

  defp models("elevenlabs", rows),
    do: Enum.map(rows, &{Map.fetch!(&1, "model_id"), codes(&1, "language_id")})

  defp models("soniox", %{"models" => rows}),
    do: Enum.map(rows, &{Map.fetch!(&1, "id"), codes(&1, "code")})

  defp codes(row, field) do
    values = Map.fetch!(row, "languages")
    codes = if field, do: Enum.map(values, &Map.fetch!(&1, field)), else: values
    true = is_list(codes) and Enum.all?(codes, &is_binary/1)
    codes
  end
end
