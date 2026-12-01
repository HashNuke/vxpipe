defmodule Vxpipe.Persistence.LanguageCatalogTest do
  use Vxpipe.Persistence.DataCase, async: false
  alias Vxpipe.Persistence.{LanguageCatalogWorker, Repo}
  alias Vxpipe.CallEngine.Speech.CatalogLanguages

  test "normalizes provider metadata and intersects per model with adapter languages" do
    for {provider, body, model, kind} <- [
          {"deepgram", ~s({"stt":[],"tts":[{"canonical_name":"flux","languages":["en","ja"]}]}),
           "flux", :tts},
          {"elevenlabs",
           ~s([{"model_id":"eleven_flash_v2_5","languages":[{"language_id":"en"},{"language_id":"unknown"}]}]),
           "eleven_flash_v2_5", :tts},
          {"soniox",
           ~s({"models":[{"id":"tts-rt-v2","languages":[{"code":"en"},{"code":"unknown"}]}]}),
           "tts-rt-v2", :tts}
        ] do
      assert :ok = LanguageCatalogWorker.store(Repo, provider, [JSON.decode!(body)])
      repo = {Vxpipe.Persistence.ProviderCatalogStore, Repo}
      assert %{values: ["en"]} = CatalogLanguages.descriptor(kind, provider, model, repo)
    end
  end

  test "a language miss consults one live metadata page and schedules the durable refresh" do
    repo = {Vxpipe.Persistence.ProviderCatalogStore, Repo}

    assert %{values: ["en"]} =
             CatalogLanguages.descriptor(:tts, "soniox", "tts-rt-v2", repo, __MODULE__)

    assert_received :queued
    assert_received :live_page
    refute_received :live_page
  end

  def enqueue("soniox"), do: send(self(), :queued)

  def live("soniox", :tts) do
    send(self(), :live_page)
    {:ok, %{"tts-rt-v2" => ["en", "unknown"]}}
  end

  test "Mistral voice filter offers base language codes and an adapter without options never asks for free text" do
    for {provider, model} <- [
          {"mistral", "voxtral-mini-tts-3-0"},
          {"elevenlabs", "eleven_multilingual_v2"}
        ] do
      assert {:ok, description} =
               Vxpipe.CallEngine.VoiceCatalog.describe(%{
                 provider: provider,
                 model: model,
                 capability: "text_to_speech"
               })

      refute Enum.any?(description.filters, &(&1.key == "language" and &1.type == "text"))

      if provider == "mistral" do
        assert %{type: "language", options: opts} =
                 Enum.find(description.filters, &(&1.key == "language"))

        assert Enum.all?(~w(fr es de hi), fn code -> Enum.any?(opts, &(&1.value == code)) end)
      end
    end
  end
end
