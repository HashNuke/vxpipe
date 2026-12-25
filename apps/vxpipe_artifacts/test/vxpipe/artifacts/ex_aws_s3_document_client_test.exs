defmodule Vxpipe.Artifacts.ExAwsS3DocumentClientTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Artifacts.ExAwsS3DocumentClient, as: Client

  @checksum :crypto.hash(:sha256, "{}")
  @options [
    request_options: [
      http_client: __MODULE__,
      virtual_host: true,
      access_key_id: "fixture",
      secret_access_key: "fixture",
      host: "objects.example.test",
      region: "auto"
    ]
  ]

  test "a virtual-hosted conditional PUT supplies the checksum read back by HEAD" do
    assert {:ok, _} = Client.put_new("calls", "probe.json", "{}", @checksum, @options)
    assert_received :uploaded
    assert {:ok, %{checksum: @checksum}} = Client.head("calls", "probe.json", @options)
  end

  test "older objects with underscore metadata remain readable" do
    assert {:ok, %{checksum: @checksum}} = Client.head("calls", "legacy.json", @options)
  end

  @behaviour ExAws.Request.HttpClient
  @impl true
  def request(:put, "https://calls.objects.example.test/probe.json", "{}", headers, _) do
    headers = Map.take(Map.new(headers), ["if-none-match", "x-amz-meta-vxpipe-sha256"])
    assert headers["if-none-match"] == "*"
    assert headers["x-amz-meta-vxpipe-sha256"] == Base.encode16(@checksum, case: :lower)
    send(self(), :uploaded)
    response([])
  end

  def request(:head, "https://calls.objects.example.test/" <> name, _, _, _) do
    key = if name == "legacy.json", do: "vxpipe_sha256", else: "vxpipe-sha256"
    response([{"x-amz-meta-" <> key, Base.encode16(@checksum, case: :lower)}])
  end

  defp response(headers), do: {:ok, %{status_code: 200, headers: headers, body: ""}}
end
