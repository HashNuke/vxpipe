defmodule Vxpipe.MCP.RetryDiagnosticsTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  alias Vxpipe.MCP.RetryDiagnostics

  test "an endpoint marker enables only bounded events for fifteen minutes" do
    endpoint = "https://example.test/#{System.unique_integer([:positive])}"

    marker =
      Path.join(
        System.tmp_dir!(),
        "vxpipe-mcp-debug-" <> Base.encode16(:crypto.hash(:sha256, endpoint), case: :lower)
      )

    on_exit(fn -> File.rm(marker) end)
    result = {:error, {:rpc, %{"code" => -32602, "message" => "secret-sentinel"}}}
    report = fn url -> RetryDiagnostics.report(result, url, :initialize) end
    refute capture_log(fn -> report.(endpoint) end) =~ "mcp_retry"
    File.touch!(marker)
    refute capture_log(fn -> report.(endpoint <> "/other") end) =~ "mcp_retry"
    log = capture_log(fn -> assert report.(endpoint) == result end)
    assert log =~ "mcp_retry stage=initialize result=rpc_-32602"
    refute log =~ "secret-sentinel"
    File.touch!(marker, System.os_time(:second) - 901)
    refute capture_log(fn -> report.(endpoint) end) =~ "mcp_retry"
  end
end
