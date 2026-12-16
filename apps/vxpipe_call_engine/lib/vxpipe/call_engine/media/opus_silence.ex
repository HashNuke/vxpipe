defmodule Vxpipe.CallEngine.Media.OpusSilence do
  @moduledoc false

  # RFC 6716 sections 3.1 and 3.2. Only the duration crosses the hold.
  # Each unit is 2.5 ms. Use a single CELT silence frame where possible,
  # otherwise pack equal-sized frames with the code 3 CBR header.
  @frames [{8, 0xF8}, {4, 0xF0}, {2, 0xE8}, {1, 0xE0}]

  def replace(payload), do: packet(duration(payload))

  def duration_us(payload), do: duration(payload) * 2_500
  def milliseconds(ms) when ms in 5..100, do: packet(div(ms * 2, 5))

  def join(left, right) do
    total = duration(left) + duration(right)
    if total <= 48, do: packet(total)
  end

  defp duration(<<config::5, _stereo::1, code::2, rest::binary>>),
    do: units(config) * count(code, rest)

  defp duration(<<>>), do: 0

  defp units(config) when config < 12, do: elem({4, 8, 16, 24}, rem(config, 4))
  defp units(config) when config < 16, do: elem({4, 8}, rem(config, 2))
  defp units(config), do: elem({1, 2, 4, 8}, rem(config, 4))

  defp count(0, _), do: 1
  defp count(3, <<_flags::2, n::6, _::binary>>), do: n
  defp count(3, <<>>), do: 0
  defp count(_, _), do: 2

  defp packet(total) when total in 1..48 do
    {size, toc} = Enum.find(@frames, fn {size, _} -> rem(total, size) == 0 end)
    count = div(total, size)
    header = if count == 1, do: <<toc>>, else: <<toc + 3, count>>
    header <> :binary.copy(<<0xFF, 0xFE>>, count)
  end

  # Ignore malformed timing rather than reflecting any caller bytes.
  defp packet(_), do: <<0xF8, 0xFF, 0xFE>>
end
