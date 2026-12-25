defmodule Vxpipe.Console.RecordingConfiguration do
  @moduledoc false

  @maximum_pull_frames 16
  @maximum_egress_frames 100
  @maximum_pending_chunks 100
  @drain_timeout_ms 30_000

  @spec build(keyword()) :: {:ok, keyword()} | {:error, atom()}
  def build(settings) when is_list(settings) do
    case nonempty(settings, :bucket, :recording_bucket_required) do
      {:ok, _bucket} -> enabled_configuration(settings)
      {:error, _reason} -> {:ok, [enabled: false]}
    end
  end

  def build(_settings), do: {:error, :invalid_recording_configuration}

  @spec playback(keyword()) :: {:ok, keyword()} | {:error, atom()}
  def playback(settings) when is_list(settings) do
    with {:ok, bucket} <- nonempty(settings, :bucket, :recording_bucket_required),
         {:ok, region_options} <- region_options(settings),
         {:ok, endpoint_options} <-
           Vxpipe.Artifacts.S3Endpoint.options(settings, :invalid_recording_endpoint) do
      {:ok,
       [
         bucket: bucket,
         client_options: [request_options: region_options ++ endpoint_options]
       ]}
    end
  end

  def playback(_settings), do: {:error, :invalid_recording_configuration}

  defp enabled_configuration(settings) do
    if Keyword.get(settings, :persistence_enabled, false) do
      with {:ok, object_store_options} <- playback(settings) do
        {:ok,
         [
           enabled: true,
           targets: [:room_track, :individual_tracks],
           maximum_egress_frames: @maximum_egress_frames,
           maximum_pull_frames: @maximum_pull_frames,
           writer:
             {Vxpipe.Artifacts.RecordingWriter,
              [
                object_store: Vxpipe.Artifacts.S3ObjectStore,
                object_store_options: object_store_options,
                maximum_pending_chunks: @maximum_pending_chunks,
                drain_timeout_ms: @drain_timeout_ms,
                metadata: [
                  writer: {Vxpipe.Persistence.EctoStorage, []},
                  maximum_attempts: 5,
                  retry_delay_ms: 250,
                  write_timeout_ms: 5_000
                ]
              ]}
         ]}
      end
    else
      {:ok, [enabled: false]}
    end
  end

  defp region_options(settings) do
    case Keyword.get(settings, :region) do
      value when value in [nil, ""] -> {:ok, []}
      value when is_binary(value) -> {:ok, [region: value]}
      _invalid -> {:error, :invalid_recording_region}
    end
  end

  defp nonempty(settings, key, error) do
    case Keyword.get(settings, key) do
      value when is_binary(value) ->
        if String.trim(value) == "", do: {:error, error}, else: {:ok, value}

      _invalid ->
        {:error, error}
    end
  end
end
