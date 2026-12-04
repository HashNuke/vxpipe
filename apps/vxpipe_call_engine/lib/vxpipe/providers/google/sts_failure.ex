defmodule Vxpipe.Providers.Google.STSFailure do
  @moduledoc false

  require Logger

  def transport_failure(stage, {:peer_closed, code}) when code in 1_000..4_999,
    do: emit_failure(stage, :peer_closed, code)

  def transport_failure(stage, reason)
      when reason in [:socket_down, :peer_closed, :session_active],
      do: emit_failure(stage, reason)

  def transport_failure(stage, _reason), do: emit_failure(stage, :connection_lost)

  def emit_failure(stage, reason), do: emit_failure(stage, reason, nil)

  defp emit_failure(stage, reason, close_code) when is_atom(stage) and is_atom(reason) do
    metadata = %{stage: stage, reason: reason}
    metadata = if close_code, do: Map.put(metadata, :close_code, close_code), else: metadata

    Logger.warning(fn ->
      suffix = if close_code, do: " close_code=#{close_code}", else: ""
      "Gemini Live session failed stage=#{stage} reason=#{reason}#{suffix}"
    end)

    :telemetry.execute(
      [:vxpipe, :providers, :google, :sts, :failure],
      %{count: 1},
      metadata
    )
  end
end
