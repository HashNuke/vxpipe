defmodule Vxpipe.Gateway.Telephony.SIP.MediaNetwork do
  @moduledoc "IPv4 hosts and bounded network prefixes allowed in a remote SDP."

  def parse!(value) do
    case String.split(value, "/", parts: 2) do
      [host] -> ipv4!(host)
      [host, prefix] -> network!(ipv4!(host), String.to_integer(prefix))
    end
  end

  def allowed?(addresses, ip) do
    Enum.any?(addresses, fn
      ^ip -> true
      first..last//1 -> inside?(number(ip), first, last)
      _ -> false
    end)
  end

  @doc false
  def inside?(value, first, last), do: first <= value and value <= last

  defp ipv4!(host) do
    case :inet.parse_ipv4strict_address(String.to_charlist(host)) do
      {:ok, {a, _, _, _} = ip} when a in 1..223 -> ip
      _ -> raise ArgumentError, "invalid media address"
    end
  end

  defp network!(ip, prefix) when prefix in 16..32 do
    first = number(ip)
    size = 2 ** (32 - prefix)
    if rem(first, size) != 0, do: raise(ArgumentError, "media prefix has host bits set")
    first..(first + size - 1)
  end

  defp network!(_, _), do: raise(ArgumentError, "invalid media network prefix")

  defp number({a, b, c, d}), do: :binary.decode_unsigned(<<a, b, c, d>>)
end
