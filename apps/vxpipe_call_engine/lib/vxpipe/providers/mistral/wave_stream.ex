defmodule Vxpipe.Providers.Mistral.WaveStream do
  @moduledoc false
  defstruct buffer: <<>>, phase: :riff, remaining: nil, played?: false

  def push(state, bytes), do: parse(state, state.buffer <> bytes)

  def complete?(state),
    do:
      state.phase == :data and state.buffer == "" and state.remaining in [0, :stream] and
        state.played?

  defp parse(%{phase: :riff} = state, <<"RIFF", _size::little-32, "WAVE", rest::binary>>),
    do: parse(%{state | phase: :format}, rest)

  defp parse(%{phase: :riff} = state, bytes) when byte_size(bytes) < 12, do: buffer(state, bytes)

  defp parse(%{phase: :chunks} = state, <<"data", size::little-32, rest::binary>>) do
    remaining = if size in [0, 0xFFFFFFFF], do: :stream, else: size
    parse(%{state | phase: :data, remaining: remaining}, rest)
  end

  defp parse(
         %{phase: phase} = state,
         <<id::binary-size(4), size::little-32, body::binary>> = bytes
       )
       when phase in [:format, :chunks] and size <= 65_536 do
    padded_size = size + rem(size, 2)

    if byte_size(body) < padded_size do
      buffer(state, bytes)
    else
      <<chunk::binary-size(^size), _padding::binary-size(rem(^size, 2)), rest::binary>> = body

      case {id, phase, chunk} do
        {"fmt ", :format,
         <<1::little-16, 1::little-16, 24_000::little-32, 48_000::little-32, 2::little-16,
           16::little-16, _::binary>>} ->
          parse(%{state | phase: :chunks}, rest)

        {metadata, _, _} when metadata not in ["fmt ", "data"] ->
          parse(state, rest)

        _ ->
          :error
      end
    end
  end

  defp parse(%{phase: phase} = state, bytes)
       when phase in [:format, :chunks] and byte_size(bytes) < 8, do: buffer(state, bytes)

  defp parse(%{phase: :data, remaining: remaining} = state, bytes)
       when remaining == :stream or byte_size(bytes) <= remaining do
    size = byte_size(bytes) - rem(byte_size(bytes), 2)
    <<pcm::binary-size(^size), tail::binary>> = bytes
    next = if remaining == :stream, do: :stream, else: remaining - size
    {:ok, %{state | buffer: tail, remaining: next, played?: state.played? or size > 0}, pcm}
  end

  defp parse(_, _), do: :error
  defp buffer(state, bytes), do: {:ok, %{state | buffer: bytes}, <<>>}
end
