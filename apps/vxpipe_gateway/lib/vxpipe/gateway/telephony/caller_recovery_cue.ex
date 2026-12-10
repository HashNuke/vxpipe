defmodule Vxpipe.Gateway.Telephony.CallerRecoveryCue do
  @moduledoc false
  alias Vxpipe.CallEngine.OpeningAudio.{Asset, AssetCache}

  def asset(kind, rate \\ 48_000) when kind in [:hearing, :repeat] and rate in [16_000, 48_000] do
    key = AssetCache.key("builtin", "caller-recovery/#{kind}", "pcm-s16le-mono-#{rate}-v1")

    case AssetCache.fetch(AssetCache, key) do
      {:ok, asset} ->
        {:ok, asset}

      :miss ->
        with {:ok, source} <- read(kind) do
          asset = Asset.at_rate(source, rate)
          _ = AssetCache.put(AssetCache, key, asset)
          {:ok, asset}
        end
    end
  end

  defp read(kind) do
    path = Application.app_dir(:vxpipe_gateway, "priv/telephony/#{kind}.s16le.gz")

    with {:ok, compressed} <- File.read(path) do
      payload = :zlib.gunzip(compressed)

      {:ok,
       %Asset{
         codec: :linear16,
         byte_order: :little,
         channels: 1,
         sample_rate: 48_000,
         duration_ms: div(byte_size(payload), 96),
         payload: payload
       }}
    end
  rescue
    ErlangError -> {:error, :invalid_audio}
  end
end
