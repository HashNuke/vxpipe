defmodule Vxpipe.CallEngine.AudioQuality do
  @moduledoc """
  Private cumulative transport observations. One observer opens a separate
  history queue per leg, off the media path. Its lifetime follows the observer
  so a final snapshot can still drain after the room has gone away.
  """
  alias Vxpipe.CallEngine.Archive.{Handoff, Subscriber, Supervisor}
  alias Vxpipe.CallEngine.ProcessNames

  @identity [:tenant_id, :call_id, :room_id, :incarnation_id]
  @enforce_keys @identity ++ [:snapshot, :observed_at]
  @derive {Inspect, only: [:observed_at]}
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          tenant_id: String.t(),
          call_id: String.t(),
          room_id: String.t(),
          incarnation_id: String.t(),
          snapshot: map(),
          observed_at: DateTime.t()
        }

  @fields ~w(participant_id leg_id stream_epoch direction observation transport codec
    clock_rate sequence final partial start_ms end_ms stale expected received missing
    jitter_ms peak_jitter_ms underruns missing_audio_ms buffer)a
  @max_integer 9_007_199_254_740_991

  @doc false
  def register(
        %{tenant_id: tenant, room_id: room, call_id: call},
        incarnation,
        %Handoff{} = archive
      ) do
    identity = %{tenant_id: tenant, room_id: room, call_id: call, incarnation_id: incarnation}
    ProcessNames.register(key(identity), {identity, archive.subscriber})
  end

  def register(_plan, _incarnation, _archive), do: :ok

  @doc "Acquire once from the observer process, never from a media callback."
  def open(%{tenant_id: _, room_id: _, incarnation_id: _} = room) do
    with {_owner, {identity, subscriber}} <- ProcessNames.lookup(key(room)),
         {:ok, options} <- Subscriber.delivery_options(subscriber),
         {:ok, handoff} <- Supervisor.open(observer_options(options)) do
      {:ok, %{identity: identity, handoff: handoff}}
    else
      _ -> {:error, :unavailable}
    end
  catch
    :exit, _ -> {:error, :unavailable}
  end

  def open(_room), do: {:error, :unavailable}

  defp key(room), do: {__MODULE__, room.tenant_id, room.room_id, room.incarnation_id}

  defp observer_options(options) do
    Keyword.merge(options,
      source: self(),
      maximum_pending_facts: min(16, options[:maximum_pending_facts]),
      maximum_attempts: 2,
      attempt_timeout_ms: 750
    )
  end

  def publish(%{identity: identity, handoff: handoff}, snapshot) do
    with {:ok, record} <- new(identity, snapshot) do
      Handoff.offer(handoff, record)
    end
  end

  def publish(_port, _snapshot), do: {:error, :unavailable}

  @doc false
  def new(identity, snapshot) do
    if valid?(snapshot) do
      fields = Map.take(identity, @identity)
      snapshot = Map.new(snapshot, fn {key, value} -> {key, compact(value)} end)

      {:ok,
       struct!(
         __MODULE__,
         Map.merge(fields, %{snapshot: snapshot, observed_at: DateTime.utc_now()})
       )}
    else
      {:error, :invalid_snapshot}
    end
  end

  defp compact(value) when is_binary(value), do: :binary.copy(value)
  defp compact(value), do: value

  @doc false
  def fields, do: @fields

  @doc false
  def valid?(snapshot) when is_map(snapshot) and map_size(snapshot) == length(@fields) do
    Enum.all?(@fields, &Map.has_key?(snapshot, &1)) and
      valid_identity?(snapshot) and valid_timing?(snapshot) and valid_metrics?(snapshot)
  end

  def valid?(_snapshot), do: false

  defp valid_identity?(snapshot) do
    Enum.all?([snapshot.participant_id, snapshot.leg_id, snapshot.stream_epoch], &identifier?/1) and
      snapshot.transport in [:sip, :webrtc, :websocket] and
      snapshot.direction in [:inbound, :outbound] and snapshot.observation in [:local, :remote] and
      {snapshot.codec, snapshot.clock_rate} in [{:pcmu, 8_000}, {:g722, 8_000}, {:opus, 48_000}] and
      snapshot.buffer in [nil, "direct_playout"]
  end

  defp identifier?(id),
    do: is_binary(id) and byte_size(id) in 1..128 and Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, id)

  defp valid_timing?(snapshot) do
    snapshot.sequence in 1..@max_integer and
      snapshot.start_ms in -@max_integer..@max_integer and
      snapshot.end_ms in -@max_integer..@max_integer and
      (snapshot.end_ms - snapshot.start_ms) in 0..@max_integer and
      Enum.all?([snapshot.final, snapshot.partial, snapshot.stale], &is_boolean/1)
  end

  defp valid_metrics?(snapshot) do
    durations = [snapshot.jitter_ms, snapshot.peak_jitter_ms, snapshot.missing_audio_ms]

    valid_counts?(snapshot) and
      (is_nil(snapshot.underruns) or snapshot.underruns in 0..@max_integer) and
      Enum.all?(durations, &(is_nil(&1) or (is_number(&1) and &1 >= 0 and &1 <= @max_integer))) and
      valid_jitter?(snapshot)
  end

  defp valid_counts?(%{expected: nil, received: nil, missing: nil}), do: true
  defp valid_counts?(%{transport: :websocket}), do: false

  defp valid_counts?(%{expected: total, received: got, missing: missing}) do
    total in 1..@max_integer and got in 0..@max_integer and missing in 0..@max_integer and
      total == got + missing
  end

  defp valid_jitter?(%{jitter_ms: nil, peak_jitter_ms: nil}), do: true
  defp valid_jitter?(%{transport: :websocket}), do: false

  defp valid_jitter?(%{jitter_ms: latest, peak_jitter_ms: peak}),
    do: is_number(latest) and is_number(peak) and latest <= peak
end
