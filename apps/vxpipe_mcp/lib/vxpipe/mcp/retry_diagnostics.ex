defmodule Vxpipe.MCP.RetryDiagnostics do
  @moduledoc false

  require Logger

  @stages [:initialize, :tools_list, :token_http, :token_exchange]
  @versions ~w(2024-11-05 2025-03-26 2025-06-18 2025-11-25 2026-07-28)
  @errors ~w(admission_failed incomplete_stream invalid_discovery_response invalid_initialize_response invalid_response timeout unsupported_content_encoding invalid_oauth_token_response oauth_grant_rejected oauth_token_exchange_failed session_expired)a

  def report(result, %URI{} = endpoint, stage), do: report(result, URI.to_string(endpoint), stage)

  def report(result, endpoint, stage) when is_binary(endpoint) and stage in @stages do
    digest = Base.encode16(:crypto.hash(:sha256, endpoint), case: :lower)
    marker = Path.join(System.tmp_dir!(), "vxpipe-mcp-debug-" <> digest)

    with {:ok, %{type: :regular, mtime: modified}} <- File.lstat(marker, time: :posix),
         true <- (System.os_time(:second) - modified) in 0..899 do
      Logger.warning(fn -> "mcp_retry stage=#{stage} result=#{category(result)}" end)
    end

    result
  end

  def report(result, _, _), do: result

  defp category({:ok, {{_, status, _}, _, _}}) when status in 100..599, do: "http_#{status}"
  defp category({:ok, _}), do: "ok"
  defp category({:error, {:http, status}}) when status in 100..599, do: "http_#{status}"

  defp category({:error, {:rpc, %{"code" => code}}}) when code in -32768..32767,
    do: "rpc_#{code}"

  defp category({:error, {:unsupported_protocol_version, [v]}}) when v in @versions,
    do: "unsupported_version_#{v}"

  defp category({:error, {kind, _}})
       when kind in [:transport, :network_policy, :unsupported_protocol_version, :size_limit],
       do: Atom.to_string(kind)

  defp category({:error, reason}) when reason in @errors, do: Atom.to_string(reason)
  defp category(_), do: "unclassified"
end
