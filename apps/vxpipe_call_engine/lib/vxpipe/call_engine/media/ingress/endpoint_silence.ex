defmodule Vxpipe.CallEngine.Media.Ingress.EndpointSilence do
  @moduledoc """
  Fill missing microphone time at the start of a data wait. A source may
  stop transmitting in silence while its last turn is still reaching the
  recognizer. Use a previously admitted format and count only retained
  timing samples. Never retain caller audio in the template.
  """
  alias Vxpipe.CallEngine.Media.{AudioFrame, OpusSilence}

  # The slowest local recognizer endpoints after 14 x 200 ms units.
  @limit 3_000
  defstruct [:template, :timer, :interval, :turn, elapsed: 0, supplied_us: 0]

  def observe(%{codec: codec, sample_rate: rate, channels: channels} = frame)
      when codec in [:linear16, :opus] and rate in 8_000..96_000 and channels in [1, 2] and
             is_integer(frame.timestamp) and is_integer(frame.sequence_number) do
    # The recognizer accepts only mono activity PCM on the input clock.
    case frame.activity_pcm do
      nil ->
        %{frame | payload: <<>>, timestamp: ending(frame)}

      %{channels: 1, sample_rate: ^rate} = pcm ->
        %{frame | payload: <<>>, activity_pcm: %{pcm | payload: <<>>}, timestamp: ending(frame)}

      _ ->
        nil
    end
  end

  def observe(_), do: nil

  def change(clock, _, nil, _, _), do: drain(clock)
  def change(clock, id, id, _, _), do: clock
  def change(%{turn: ref} = clock, _, _, _, _) when is_reference(ref), do: clock
  def change(_, _, _, nil, _), do: nil

  def change(_, _, _, template, limit) do
    # Small tracks may admit just one packet of decoded activity PCM.
    interval =
      Enum.find([100, 80, 60, 40, 20, 10, 5], fn ms ->
        AudioFrame.bytes(silence(template, ms, 0)) <= limit
      end)

    if interval, do: schedule(%__MODULE__{template: template, interval: interval})
  end

  defp drain(%{turn: ref} = clock) when is_reference(ref), do: clock
  defp drain(_), do: nil

  # A second queued pre-hold turn may still surface while held. After
  # release only a suppressed turn already in progress needs draining.
  def boundary(%__MODULE__{} = clock, ref, :started, true), do: %{clock | turn: ref}
  def boundary(%{turn: ref} = clock, ref, :ended, true), do: %{clock | turn: nil}
  def boundary(%{turn: ref}, ref, :ended, false), do: nil
  def boundary(clock, _, _, _), do: clock

  defp schedule(%{elapsed: elapsed}) when elapsed >= @limit, do: nil

  defp schedule(clock),
    do: %{clock | timer: :erlang.start_timer(clock.interval, self(), :wait_endpoint)}

  def count(nil, _), do: nil

  def count(
        %{template: %{codec: codec, sample_rate: rate, channels: channels}} = clock,
        %{codec: codec, sample_rate: rate, channels: channels, timestamp: timestamp} = frame
      )
      when is_integer(timestamp) do
    sample = clock.template
    # Only the ingress uses synthetic sequence numbers. Delivery acknowledgements
    # also match a fresh reference, and the caller sees no timing events.
    next = %{
      sample
      | timestamp: max(sample.timestamp, ending(frame)),
        sequence_number: sample.sequence_number + 1
    }

    %{clock | template: next, supplied_us: clock.supplied_us + duration(frame)}
  end

  def count(clock, _), do: clock

  defp ending(frame), do: frame.timestamp + div(duration(frame) * frame.sample_rate, 1_000_000)
  defp duration(%{codec: :opus} = frame), do: OpusSilence.duration_us(frame.payload)

  defp duration(frame),
    do: div(byte_size(frame.payload) * 500_000, frame.sample_rate * frame.channels)

  def tick(clock, now) do
    elapsed = clock.elapsed + clock.interval
    ms = min(clock.interval, missing(elapsed * 1_000, clock.supplied_us))
    frame = if ms > 0, do: silence(clock.template, ms, now)
    {schedule(%{clock | elapsed: elapsed}), frame}
  end

  @doc false
  def missing(due, supplied) do
    cond do
      supplied >= due -> 0
      due - supplied >= 100_000 -> 100
      true -> div(due - supplied, 5_000) * 5
    end
  end

  defp silence(frame, ms, now) do
    payload =
      case frame.codec do
        :opus -> OpusSilence.milliseconds(ms)
        :linear16 -> mute(frame, ms)
      end

    pcm =
      if frame.activity_pcm do
        %{frame.activity_pcm | payload: mute(frame.activity_pcm, ms), timestamp: frame.timestamp}
      end

    %{
      frame
      | received_at: now,
        sequence_number: frame.sequence_number + 1,
        payload: payload,
        activity_pcm: pcm
    }
  end

  defp mute(format, ms),
    do: :binary.copy(<<0, 0>>, div(ms * format.sample_rate, 1_000) * format.channels)
end
