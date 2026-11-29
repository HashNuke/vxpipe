defmodule Vxpipe.Providers.Soniox.VoicesTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.VoiceCatalog
  @scope %{provider: "soniox", capability: "text_to_speech", model: "tts-rt-v2"}
  @payload %{"region" => "eu", "api_key" => "test"}
  @opts [plug: {Req.Test, __MODULE__}]

  test "shared voices retain filters on subsequent pages and expose exact IDs and metadata" do
    assert {:ok, %{search: false}} = VoiceCatalog.describe(@scope)

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.host == "api.eu.soniox.com"
      assert conn.request_path == "/v1/shared-voices"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test"]

      assert Plug.Conn.fetch_query_params(conn).params == %{
               "model" => "tts-rt-v2",
               "gender" => "male",
               "style" => "smooth",
               "cursor" => "next",
               "limit" => "50"
             }

      Req.Test.json(conn, %{
        voices: [%{id: "Adrian", description: "Warm", accent: "british", style: ["smooth"]}],
        next_page_cursor: nil
      })
    end)

    assert {:ok, %{voices: [voice], nextCursor: nil}} =
             VoiceCatalog.list(
               @scope,
               %{"filters" => %{"gender" => "male", "style" => "smooth"}, "cursor" => "next"},
               @payload,
               @opts
             )

    assert %{id: "Adrian", name: "Adrian", description: "Warm"} = voice
    assert Enum.map(voice.attributes, & &1.value) == ["british", "smooth"]
  end

  test "a repeated cursor fails pagination and an invalid filter never reaches the catalog" do
    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{voices: [], next_page_cursor: "repeat"}))

    assert {:error, :invalid_voice_catalog_response} =
             VoiceCatalog.list(@scope, %{"cursor" => "repeat"}, @payload, @opts)

    assert {:error, :invalid_voice_query} =
             VoiceCatalog.list(@scope, %{"filters" => %{"gender" => "invalid"}}, @payload, @opts)
  end

  test "unknown saved voice is absent after the last page and errors stay distinct" do
    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{voices: [], next_page_cursor: nil}))
    assert {:ok, nil} = VoiceCatalog.get(@scope, "Unknown", @payload, @opts)
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 429, ""))
    assert {:error, :voice_catalog_rate_limited} = VoiceCatalog.list(@scope, %{}, @payload, @opts)
  end
end
