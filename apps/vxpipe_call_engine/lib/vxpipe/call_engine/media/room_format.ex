defmodule Vxpipe.CallEngine.Media.RoomFormat do
  @moduledoc "Room PCM format captured when a media resource starts."

  alias Vxpipe.CallEngine.RoomMixer

  def validate(%{sample_rate: rate, channels: 1, frame_samples: samples})
      when rate in [16_000, 48_000] and samples == div(rate, 50), do: :ok

  def validate(_format) do
    {:error,
     Vxpipe.CallEngine.Error.new(
       :unsupported_call_plan,
       "Room audio requires mono 16 or 48 kHz PCM in 20 ms frames."
     )}
  end

  def for_incarnation(incarnation_id) do
    case RoomMixer.whereis(incarnation_id) do
      nil ->
        default_format()

      mixer ->
        {:ok, configuration} = RoomMixer.ingress_configuration(mixer)
        Map.take(configuration, [:sample_rate, :channels, :frame_samples])
    end
  end

  def from_options(options) do
    Keyword.get_lazy(options, :room_format, fn ->
      case Keyword.fetch(options, :incarnation_id) do
        {:ok, id} when is_binary(id) -> for_incarnation(id)
        _ -> default_format()
      end
    end)
  end

  defp default_format do
    :vxpipe_call_engine
    |> Application.fetch_env!(Vxpipe.CallEngine.Application)
    |> Keyword.fetch!(:room_mixer)
    |> Keyword.take([:sample_rate, :channels, :frame_samples])
    |> Map.new()
  end
end
