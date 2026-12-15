defmodule Vxpipe.Gateway.TestSIPCaller do
  @moduledoc "An independent loopback SIPp caller that stays connected until Gateway sends BYE."

  def ports(count) do
    sockets =
      for _ <- 1..count do
        {:ok, socket} = :gen_udp.open(0, ip: {127, 0, 0, 1})
        socket
      end

    for socket <- sockets do
      {:ok, port} = :inet.port(socket)
      :gen_udp.close(socket)
      port
    end
  end

  def dial(peer, port) do
    xml = Path.expand("../integration/sip/incoming.xml", __DIR__)

    Task.async(fn ->
      System.cmd(
        "sipp",
        [
          "127.0.0.1:#{port}",
          "-sf",
          xml,
          "-i",
          "127.0.0.1",
          "-p",
          to_string(peer),
          "-m",
          "1",
          "-timeout",
          "12s",
          "-nostdin"
        ],
        stderr_to_stdout: true
      )
    end)
  end
end
