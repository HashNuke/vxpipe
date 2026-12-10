defmodule Vxpipe.CallEngine.WaitSounds.Cursor do
  @moduledoc false

  @spec next(binary(), non_neg_integer(), boolean(), pos_integer()) ::
          :complete | {binary(), non_neg_integer()}
  def next(payload, offset, false, _frame_bytes) when offset >= byte_size(payload), do: :complete

  def next(payload, offset, false, frame_bytes) do
    size = min(frame_bytes, byte_size(payload) - offset)
    {binary_part(payload, offset, size), offset + size}
  end

  def next(payload, offset, true, frame_bytes) do
    take(payload, rem(offset, byte_size(payload)), frame_bytes, [])
  end

  defp take(_payload, offset, 0, parts),
    do: {parts |> Enum.reverse() |> IO.iodata_to_binary(), offset}

  defp take(payload, offset, remaining, parts) do
    size = min(remaining, byte_size(payload) - offset)
    part = binary_part(payload, offset, size)
    take(payload, rem(offset + size, byte_size(payload)), remaining - size, [part | parts])
  end
end
