defmodule Vxpipe.Providers.FishAudio.Protocol do
  @moduledoc false

  def frame(map), do: {:binary, Msgpax.pack!(map, iodata: false)}
  def audio(pcm), do: frame(%{type: "audio", data: Msgpax.Bin.new(pcm)})

  def decode({:binary, bytes}) when is_binary(bytes) and byte_size(bytes) <= 1_048_576 do
    case Msgpax.unpack(bytes, binary: true) do
      {:ok, value} when is_map(value) and not is_struct(value) -> {:ok, value}
      _ -> {:error, :invalid_message}
    end
  end

  def decode(_), do: {:error, :invalid_message}
end
