defmodule Vxpipe.Providers.FishAudio.CatalogTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.VoiceCatalog
  alias Vxpipe.CallEngine.Speech.ConversationLanguages
  @scope %{provider: "fish_audio", model: "s2.1-pro", capability: "text_to_speech"}
  @key %{"api_key" => "test-binding"}
  @plug [plug: {Req.Test, __MODULE__}]
  @id "9a9cf47702da476aa4629e2506d4a857"

  test "malformed credentials are rejected before workspace discovery or saved voice lookup" do
    for payload <- [%{}, %{"api_key" => ""}, Map.put(@key, "region", "other")] do
      assert {:error, :voice_catalog_credentials_rejected} =
               VoiceCatalog.list(@scope, %{}, payload, @plug)

      assert {:error, :voice_catalog_credentials_rejected} =
               VoiceCatalog.get(@scope, @id, payload, @plug)
    end
  end

  test "workspace pages and saved voice lookup use the effective credential" do
    voice = %{
      "_id" => @id,
      "type" => "tts",
      "state" => "trained",
      "title" => "Test",
      "languages" => ["es", "en"]
    }

    Req.Test.stub(__MODULE__, fn conn ->
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-binding"]

      case conn.request_path do
        "/model" ->
          assert Plug.Conn.fetch_query_params(conn).params == %{
                   "self" => "true",
                   "title" => "Test",
                   "language" => "es",
                   "page_number" => "2",
                   "page_size" => "50"
                 }

          Req.Test.json(conn, %{
            items: [voice, Map.put(voice, "dmca_taken_down", true)],
            total: 120,
            has_more: true
          })

        "/model/" <> @id ->
          Req.Test.json(conn, voice)
      end
    end)

    assert {:ok, %{voices: [entry], nextCursor: "3"}} =
             VoiceCatalog.list(
               @scope,
               %{
                 "search" => "Test",
                 "filters" => %{"self" => true, "language" => "es"},
                 "cursor" => "2"
               },
               @key,
               @plug
             )

    assert Enum.map(entry.attributes, & &1.value) == ["es", "en"]
    assert Enum.uniq_by(entry.attributes, & &1.key) == entry.attributes
    assert entry.id == @id and entry.name == "Test"
    assert {:ok, ^entry} = VoiceCatalog.get(@scope, @id, @key, @plug)
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 404, "unavailable"))
    assert {:ok, nil} = VoiceCatalog.get(@scope, @id, @key, @plug)
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 429, "limit"))
    assert {:error, :voice_catalog_rate_limited} = VoiceCatalog.list(@scope, %{}, @key, @plug)
  end

  test "normalization preserves regional distinctions and recognition sends no language hint" do
    for {tag, expected} <- [
          {"es-MX", ["es-MX"]},
          {"cmn-TW", ["zh-TW"]},
          {"yue-Hant-HK", []},
          {"zh-HK", []},
          {"es-419", []},
          {"pt-PT", []},
          {"en", ["en"]}
        ] do
      assert ConversationLanguages.resolve([tag], :tts, "fish_audio", "s2.1-pro") == expected
      assert ConversationLanguages.resolve([tag], :stt, "fish_audio", "transcribe-stream-1") == []
    end
  end
end
