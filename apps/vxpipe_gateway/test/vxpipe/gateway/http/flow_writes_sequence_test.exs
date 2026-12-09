defmodule Vxpipe.Gateway.HTTP.FlowWritesSequenceTest do
  use ExUnit.Case, async: true
  import Plug.Conn
  import Plug.Test
  alias Vxpipe.Gateway.HTTP.Endpoint

  @tenant "AAAAAAAAAAAAAAAA"
  @tenant_path "/api/tenants/#{@tenant}/flows"

  test "update forwards base_revision, create rejects an unsolicited base" do
    assert request(:put, @tenant_path <> "/existing", "tenant-key", %{
             "source" => %{},
             "base_revision" => 3
           }).status == 201

    assert_received {:save, _, @tenant, %{}, "existing", %{}, 3, nil}

    assert request(:post, @tenant_path, "tenant-key", %{
             "source" => %{},
             "base_revision" => 3
           }).status == 400

    refute_received {:save, _, @tenant, %{}, nil, %{}, 3, _}

    for bad <- [
          %{"source" => %{}, "base_revision" => 0},
          %{"source" => %{}, "base_revision" => "1"},
          %{"source" => %{}, "base_revision" => 2_147_483_648}
        ] do
      assert request(:put, @tenant_path <> "/existing", "tenant-key", bad).status == 400
    end

    refute_received {:save, _, _, _, _, _, 0, _}
  end

  test "save forwards the editor mentions version and rejects unknown versions" do
    assert request(:put, @tenant_path <> "/existing", "tenant-key", %{
             "source" => %{},
             "base_revision" => 2,
             "prompt_mentions_version" => 1
           }).status == 201

    assert_received {:save, _, @tenant, %{}, "existing", %{}, 2, 1}

    assert request(:post, @tenant_path, "tenant-key", %{
             "source" => %{},
             "prompt_mentions_version" => 1
           }).status == 201

    assert_received {:save, _, @tenant, %{}, nil, %{}, nil, 1}

    for bad <- [
          %{"source" => %{}, "prompt_mentions_version" => 0},
          %{"source" => %{}, "prompt_mentions_version" => "1"},
          %{"source" => %{}, "prompt_mentions_version" => 2},
          %{"source" => %{}, "prompt_mentions_version" => nil},
          %{
            "source" => %{},
            "base_revision" => 2,
            "prompt_mentions_version" => nil
          }
        ] do
      assert request(:put, @tenant_path <> "/existing", "tenant-key", bad).status == 400
    end

    for bad <- [
          %{"source" => %{}, "prompt_mentions_version" => 2},
          %{"source" => %{}, "prompt_mentions_version" => nil}
        ] do
      assert request(:post, @tenant_path, "tenant-key", bad).status == 400
    end

    refute_received {:save, _, _, _, _, _, _, 2}
  end

  defp request(method, path, key, body) do
    options =
      Endpoint.init(
        flow_authoring: [
          enabled: true,
          browser_auth: nil,
          backend: {Vxpipe.Gateway.TestFlowAuthoringBackend, {self(), nil}}
        ]
      )

    conn =
      conn(method, path, JSON.encode!(body)) |> put_req_header("content-type", "application/json")

    conn = if key, do: put_req_header(conn, "authorization", "Bearer " <> key), else: conn
    Endpoint.call(conn, options)
  end
end
