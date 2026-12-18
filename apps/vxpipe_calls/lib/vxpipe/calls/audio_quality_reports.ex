defmodule Vxpipe.Calls.AudioQualityReports do
  @moduledoc "Tenant-scoped latest observations for live and archived calls."
  alias Vxpipe.CallEngine.AudioQuality
  alias Vxpipe.Calls.{CallReadAccess, Repositories}

  @limit 128
  @stale_ms 5_000
  @enum_fields [:transport, :direction, :observation, :codec]
  @enum_values Map.new(
                 ~w(sip webrtc websocket inbound outbound local remote pcmu g722 opus)a,
                 &{Atom.to_string(&1), &1}
               )

  def store(%AudioQuality{} = record, options) do
    with true <- AudioQuality.valid?(record.snapshot),
         {:ok, repository} <- Repositories.fetch(options, :archive_repository) do
      snapshot = map_enums(record.snapshot, &Atom.to_string/1)

      projection = %{
        tenant_key: record.tenant_id,
        call_id: record.call_id,
        room_id: record.room_id,
        incarnation_id: record.incarnation_id,
        observed_at: record.observed_at,
        snapshot: snapshot
      }

      optional_call(repository, :store_audio_quality, [projection])
    else
      false -> {:error, :invalid_audio_quality}
      error -> error
    end
  end

  def fetch(authority, call_id, options)
      when is_binary(call_id) and byte_size(call_id) in 1..256 and is_list(options) do
    with {:ok, tenant} <- CallReadAccess.tenant_key(authority, :invalid_audio_quality_request),
         {:ok, repository} <- Repositories.fetch(options, :archive_repository),
         {:ok, result} <-
           optional_call(repository, :fetch_audio_quality, [tenant, call_id, @limit + 1]) do
      project(result, call_id, DateTime.utc_now())
    end
  end

  def fetch(_authority, _call_id, _options), do: {:error, :invalid_audio_quality_request}

  defp optional_call({module, _} = repository, function, args) do
    if Code.ensure_loaded?(module) and function_exported?(module, function, length(args) + 1),
      do: Repositories.call(repository, function, args),
      else: {:error, :repository_unavailable}
  end

  defp project(%{streams: records, ended: ended}, call_id, now) do
    {records, overflow} = Enum.split(records, @limit)

    if Enum.all?(records, &valid_record?/1) do
      streams = Enum.map(records, &project_stream(&1, ended, overflow != [], now))
      {:ok, %{call_id: call_id, streams: streams}}
    else
      {:error, :invalid_audio_quality}
    end
  end

  defp valid_record?(%{observed_at: %DateTime{}, snapshot: snapshot}) when is_map(snapshot) do
    snapshot |> map_enums(&Map.get(@enum_values, &1)) |> AudioQuality.valid?()
  end

  defp valid_record?(_record), do: false

  defp map_enums(snapshot, fun) do
    Enum.reduce(@enum_fields, snapshot, fn key, acc ->
      Map.update(acc, key, nil, fun)
    end)
  end

  defp project_stream(%{observed_at: at, snapshot: snapshot}, ended, truncated, now) do
    expired = not snapshot.final and DateTime.diff(now, at, :millisecond) >= @stale_ms
    partial = snapshot.partial or truncated or incomplete?(snapshot.final, ended, expired)
    %{snapshot | stale: snapshot.stale or expired, partial: partial}
  end

  @doc false
  def incomplete?(final, ended, expired), do: not final and (ended or expired)
end
