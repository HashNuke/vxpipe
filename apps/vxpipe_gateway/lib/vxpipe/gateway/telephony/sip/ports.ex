defmodule Vxpipe.Gateway.Telephony.SIP.Ports do
  @moduledoc "Reserve a pair of adjacent UDP ports owned by the call process."

  def reserve(ip, range) do
    Enum.reduce_while(range, {:error, :media_capacity}, fn port, error ->
      case rem(port, 2) == 0 and (port + 1) in range and open(ip, port) do
        {:ok, pair} -> {:halt, {:ok, pair}}
        _ -> {:cont, error}
      end
    end)
  end

  # Sockets remain passive until the dialog is confirmed. Never replay early
  # media into a room. Refuse an overloaded socket instead of blocking setup.
  def discard_early(%{rtp: rtp, rtcp: rtcp}) do
    with :ok <- discard(rtp, 256), do: discard(rtcp, 64)
  end

  defp discard(_, 0), do: {:error, :media_overflow}

  defp discard(socket, count) do
    case :gen_udp.recv(socket, 0, 0) do
      {:error, :timeout} -> :ok
      {:ok, _} -> discard(socket, count - 1)
      error -> error
    end
  end

  def close(%{rtp: rtp, rtcp: rtcp}) do
    :gen_udp.close(rtp)
    :gen_udp.close(rtcp)
  end

  defp open(ip, port) do
    opts = [:binary, ip: ip, active: false]

    with {:ok, rtp} <- :gen_udp.open(port, opts) do
      case :gen_udp.open(port + 1, opts) do
        {:ok, rtcp} ->
          {:ok, %{rtp: rtp, rtcp: rtcp, port: port}}

        error ->
          :gen_udp.close(rtp)
          error
      end
    end
  end
end
