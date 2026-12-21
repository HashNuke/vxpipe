defmodule Vxpipe.CallEngine.RoomRecording.SubscriptionState do
  @moduledoc false

  alias Vxpipe.CallEngine.Recording.Stream
  alias Vxpipe.CallEngine.RoomMixer.Subscription
  alias Vxpipe.CallEngine.RoomRecording.{Configuration, Output}

  @enforce_keys [:subscription, :target, :outputs]
  defstruct @enforce_keys ++ [required_modes: nil, pending_inputs: %{}]

  @type t :: %__MODULE__{
          subscription: Subscription.t(),
          target: Configuration.target(),
          outputs: %{optional(Stream.mode()) => Output.t()},
          required_modes: MapSet.t(Stream.mode()) | nil,
          pending_inputs: %{optional({String.t(), String.t()}) => non_neg_integer()}
        }

  # An idempotent refresh can precede the microphone's first frame. Keep
  # its grant only while this speaker is selected in the same interval.
  # Once a connection has a negotiated track, only that exact track may bind.
  def select(%{pending_inputs: pending} = stream, modes, _interval) when map_size(pending) == 0,
    do: %{stream | required_modes: modes}

  def select(stream, modes, interval) do
    tracks = MapSet.to_list(modes)

    pending =
      Map.filter(stream.pending_inputs, fn {{participant, connection}, granted} ->
        granted == interval and needs_input?(tracks, participant, connection)
      end)

    %{stream | required_modes: modes, pending_inputs: pending}
  end

  def needs_input?(tracks, participant, connection),
    do: needs_input?(tracks, participant, connection, false)

  defp needs_input?([], _, _, selected?), do: selected?

  defp needs_input?(
         [{:individual_track, participant, connection, _} | _],
         participant,
         connection,
         _
       ),
       do: false

  defp needs_input?([{:individual_track, participant, _, _} | rest], participant, connection, _),
    do: needs_input?(rest, participant, connection, true)

  defp needs_input?([_ | rest], participant, connection, selected?),
    do: needs_input?(rest, participant, connection, selected?)

  # A permit covers one new microphone. The mixer supplies the track ID
  # only after it accepts real audio under the same recording interval.
  @doc false
  def take_input(pending, {:individual_track, participant, connection, _}, interval) do
    key = {participant, connection}

    case Map.fetch(pending, key) do
      {:ok, ^interval} -> {:ok, Map.delete(pending, key)}
      _ -> :unprepared
    end
  end

  def take_input(_pending, _mode, _interval), do: :unprepared
end
