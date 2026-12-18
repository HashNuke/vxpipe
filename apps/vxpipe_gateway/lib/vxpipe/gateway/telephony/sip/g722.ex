defmodule Vxpipe.Gateway.Telephony.SIP.G722 do
  @moduledoc "A single SIP owner's duplex 64 kb/s Rust port. Discard on any failure."

  alias Vxpipe.Gateway.Media.Registry, as: MediaRegistry

  def capabilities(config, enabled \\ Application.get_env(:vxpipe_gateway, :sip_wideband, [])) do
    provider = Map.get(config, :provider, :telnyx)

    with true <- provider in [:asterisk, :telnyx] and provider in enabled,
         {:ok, port} <- open() do
      result =
        with {:ok, wire} <- encode(port, <<0::5120>>),
             {:ok, <<_::5120>>} <- decode(port, wire),
             do: [:g722, :pcmu],
             else: (_ -> [:pcmu])

      close(port)
      result
    else
      _ -> [:pcmu]
    end
  end

  def start_stream(:pcmu, _), do: {:ok, nil}

  def start_stream(:g722, stream) do
    with {:ok, port} <- open(),
         {:ok, _} <- Registry.register(MediaRegistry, {__MODULE__, stream}, :g722) do
      {:ok, port}
    end
  end

  def input_options(owner, stream) do
    if active?(owner, stream), do: [track_id: stream, wideband: true], else: [track_id: stream]
  end

  def active?(owner, stream) do
    Registry.lookup(MediaRegistry, {__MODULE__, stream}) == [{owner, :g722}]
  end

  def open do
    path = Application.app_dir(:vxpipe_gateway, "priv/sip_g722")
    port = Port.open({:spawn_executable, path}, [:binary, :exit_status])

    case read(port, 1, <<>>) do
      {:ok, "R"} -> {:ok, port}
      _ -> close(port)
    end
  rescue
    _error in [ErlangError, ArgumentError] -> {:error, :codec_unavailable}
  end

  def encode(port, <<_::5120>> = pcm), do: exchange(port, [?E, pcm], 160)
  def decode(port, <<_::1280>> = audio), do: exchange(port, [?D, audio], 640)

  defp exchange(port, data, size) do
    if Port.command(port, data, [:nosuspend]), do: read(port, size, <<>>), else: close(port)
  rescue
    ArgumentError -> {:error, :codec_unavailable}
  end

  defp read(_port, size, result) when byte_size(result) == size, do: {:ok, result}

  defp read(port, size, result) do
    receive do
      {^port, {:data, data}} when byte_size(data) + byte_size(result) <= size ->
        read(port, size, result <> data)

      {^port, {:exit_status, _}} ->
        {:error, :codec_unavailable}
    after
      200 -> close(port)
    end
  end

  defp close(port) do
    if Port.info(port), do: Port.close(port)
    {:error, :codec_unavailable}
  end
end
