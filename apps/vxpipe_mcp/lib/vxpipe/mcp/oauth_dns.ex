defmodule Vxpipe.MCP.OAuthDns do
  @moduledoc """
  Owned DNS resolution with bounded timeouts and public-address policy.

  Resolution bounding follows ExMCP's DNS resolver and the address policy
  mirrors ExMCP's network policy (MIT, Copyright (c) 2025 ExMCP Contributors);
  see NOTICE.
  """

  import Bitwise

  def resolve(host, timeout_ms) when is_binary(host) and is_integer(timeout_ms) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, address} -> {:ok, [address]}
      {:error, :einval} -> resolve_hostname(host, timeout_ms)
    end
  end

  def resolve_direct(host) when is_binary(host) do
    hostname = String.to_charlist(host)

    case :inet.parse_address(hostname) do
      {:ok, address} ->
        {:ok, [address]}

      {:error, :einval} ->
        addresses =
          [:inet, :inet6]
          |> Enum.flat_map(fn family ->
            case :inet.getaddrs(hostname, family) do
              {:ok, found} -> found
              {:error, _} -> []
            end
          end)
          |> Enum.uniq()

        if addresses == [], do: {:error, :dns_failed}, else: {:ok, addresses}
    end
  end

  def public_address?({a, b, c, d})
      when a in 0..255 and b in 0..255 and c in 0..255 and d in 0..255 do
    not restricted_ipv4?(a, b, c, d)
  end

  def public_address?({a, b, c, d, e, f, g, h} = address)
      when a in 0..65_535 and b in 0..65_535 and c in 0..65_535 and d in 0..65_535 and
             e in 0..65_535 and f in 0..65_535 and g in 0..65_535 and h in 0..65_535 do
    case address do
      {0, 0, 0, 0, 0, 65_535, high, low} ->
        public_address?({high >>> 8, high &&& 255, low >>> 8, low &&& 255})

      _other ->
        global_ipv6?(address) and not reserved_ipv6?(address)
    end
  end

  def public_address?(_address), do: false

  def loopback_address?({127, _b, _c, _d}), do: true
  def loopback_address?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  def loopback_address?(_address), do: false

  defp resolve_hostname(host, timeout_ms) do
    parent = self()
    ref = make_ref()

    pid =
      spawn_link(fn ->
        result =
          try do
            resolve_direct(host)
          rescue
            _ -> {:error, :dns_failed}
          catch
            _, _ -> {:error, :dns_failed}
          end

        send(parent, {ref, result})
      end)

    monitor = Process.monitor(pid)

    receive do
      {^ref, result} ->
        Process.demonitor(monitor, [:flush])
        result

      {:DOWN, ^monitor, :process, ^pid, _reason} ->
        {:error, :dns_failed}
    after
      timeout_ms ->
        Process.unlink(pid)
        Process.exit(pid, :kill)
        await_down(monitor, pid)
        {:error, :dns_timeout}
    end
  end

  defp await_down(monitor, pid) do
    receive do
      {:DOWN, ^monitor, :process, ^pid, _} -> :ok
    after
      5_000 -> Process.demonitor(monitor, [:flush])
    end
  end

  defp restricted_ipv4?(a, _b, _c, _d) when a in [0, 10, 127] or a >= 224, do: true
  defp restricted_ipv4?(100, b, _c, _d) when b in 64..127, do: true
  defp restricted_ipv4?(169, 254, _c, _d), do: true
  defp restricted_ipv4?(172, b, _c, _d) when b in 16..31, do: true
  defp restricted_ipv4?(192, b, _c, _d) when b in [0, 168], do: true
  defp restricted_ipv4?(192, 88, 99, _d), do: true
  defp restricted_ipv4?(198, b, _c, _d) when b in 18..19, do: true
  defp restricted_ipv4?(198, 51, 100, _d), do: true
  defp restricted_ipv4?(203, 0, 113, _d), do: true
  defp restricted_ipv4?(_a, _b, _c, _d), do: false

  defp global_ipv6?({first, _b, _c, _d, _e, _f, _g, _h}), do: (first &&& 0xE000) == 0x2000

  defp reserved_ipv6?({0x2001, 0x0DB8, _c, _d, _e, _f, _g, _h}), do: true
  defp reserved_ipv6?({0x3FFF, b, _c, _d, _e, _f, _g, _h}) when b <= 0x0FFF, do: true
  defp reserved_ipv6?({0x2001, 0x0000, _c, _d, _e, _f, _g, _h}), do: true
  defp reserved_ipv6?({0x2001, 0x0002, _c, _d, _e, _f, _g, _h}), do: true

  defp reserved_ipv6?({0x2001, b, _c, _d, _e, _f, _g, _h}) when b in 0x0010..0x002F,
    do: true

  defp reserved_ipv6?({0x2002, _b, _c, _d, _e, _f, _g, _h}), do: true
  defp reserved_ipv6?(_address), do: false
end
