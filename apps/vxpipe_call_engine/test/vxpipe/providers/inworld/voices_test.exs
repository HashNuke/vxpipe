defmodule Vxpipe.Providers.Inworld.VoicesTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.VoiceCatalog

  @scope %{provider: "inworld", capability: "text_to_speech", model: "inworld-tts-2"}
  @payload %{"api_key" => "Zml4dHVyZQ=="}

  test "workspace search and saved ID lookup follow opaque cursors" do
    plug = fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      assert conn.host == "api.inworld.ai"
      assert conn.request_path == "/voices/v1/voices"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Basic Zml4dHVyZQ=="]
      assert conn.params["pageSize"] == "50"

      case conn.params["pageToken"] do
        nil ->
          Req.Test.json(conn, %{voices: [], nextPageToken: "next/+"})

        "next/+" ->
          Req.Test.json(conn, %{
            voices: [
              %{
                voiceId: "Ashley",
                displayName: "Studio",
                languageCode: "en-US",
                description: "Bright"
              }
            ]
          })
      end
    end

    assert {:ok, %{voices: [], nextCursor: "next/+"}} =
             VoiceCatalog.list(@scope, %{}, @payload, plug: plug)

    assert {:ok, %{voices: [entry], nextCursor: nil}} =
             VoiceCatalog.list(@scope, %{"cursor" => "next/+", "search" => "bright"}, @payload,
               plug: plug
             )

    assert %{id: "Ashley", name: "Studio", description: "Bright", attributes: [%{value: "en-US"}]} =
             entry

    assert {:ok, ^entry} = VoiceCatalog.get(@scope, "Ashley", @payload, plug: plug)
    assert {:ok, nil} = VoiceCatalog.get(@scope, "stale", @payload, plug: plug)
  end

  test "preview uses the selected voice and model and redacts rejection" do
    for {status, expected} <- [
          {200, {:ok, "fixture-audio"}},
          {403, {:error, :voice_catalog_credentials_rejected}}
        ] do
      plug = fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        assert conn.request_path == "/tts/v1/voice:preview"
        assert conn.params == %{"voice_id" => "Ashley", "model_id" => "inworld-tts-2"}
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Basic Zml4dHVyZQ=="]

        conn
        |> Plug.Conn.put_status(status)
        |> Req.Test.json(%{audioContent: Base.encode64("fixture-audio")})
      end

      assert VoiceCatalog.preview(@scope, "Ashley", @payload, plug: plug) == expected
    end
  end
end
