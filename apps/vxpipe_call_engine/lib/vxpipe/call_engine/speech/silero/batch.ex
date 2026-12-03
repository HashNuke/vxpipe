defmodule Vxpipe.CallEngine.Speech.Silero.Batch do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.Silero.Model

  # Per stream: 64 context samples, then two layers of 128 hidden values.
  @initial_state :binary.copy(<<0>>, (64 + 2 * 128) * 4)
  def initial_state, do: @initial_state

  def run(%Model{} = model, rows) when length(rows) in 1..16 do
    size = length(rows)
    prepared = Enum.map(rows, &prepare/1)
    inputs = Enum.map(prepared, &elem(&1, 0))
    first = Enum.map(prepared, &elem(&1, 1))
    second = Enum.map(prepared, &elem(&1, 2))
    contexts = Enum.map(prepared, &elem(&1, 3))

    audio = tensor(inputs, {size, 576})
    hidden = tensor([first, second], {2, size, 128})
    {scores, next} = Ortex.run(model.resource, {audio, hidden, model.sample_rate})
    {^size, 1} = Nx.shape(scores)
    {2, ^size, 128} = Nx.shape(next)
    layer_bytes = size * 512
    <<first::binary-size(^layer_bytes), second::binary-size(^layer_bytes)>> = little_floats(next)

    results =
      Enum.zip_with([Nx.to_flat_list(scores), contexts, layers(first), layers(second)], fn
        [score, context, a, b] when is_number(score) and score >= 0 and score <= 1 ->
          :ok = validate_floats(a)
          :ok = validate_floats(b)
          {score, context <> a <> b}
      end)

    {:ok, results}
  rescue
    _ -> {:error, :classification_failed}
  end

  def run(%Model{}, _rows), do: {:error, :classification_failed}

  defp prepare(
         {<<pcm::binary-size(1024)>>,
          <<ctx::binary-size(256), a::binary-size(512), b::binary-size(512)>> = state}
       ) do
    :ok = validate_floats(state)
    samples = for <<n::signed-little-16 <- pcm>>, into: <<>>, do: <<n / 32_768::float-little-32>>
    {[ctx, samples], a, b, binary_part(samples, 448 * 4, 64 * 4)}
  end

  defp layers(bytes), do: for(<<layer::binary-size(512) <- bytes>>, do: layer)

  # Float matching rejects NaN and infinity at the packed-state boundary.
  defp validate_floats(<<_::float-little-32, rest::binary>>), do: validate_floats(rest)
  defp validate_floats(<<>>), do: :ok

  defp tensor(parts, shape) do
    parts
    |> IO.iodata_to_binary()
    |> swap_if_big_endian()
    |> Nx.from_binary(:f32)
    |> Nx.reshape(shape)
  end

  defp little_floats(tensor), do: tensor |> Nx.to_binary() |> swap_if_big_endian()

  defp swap_if_big_endian(bytes) do
    case System.endianness() do
      :little -> bytes
      :big -> for <<word::little-32 <- bytes>>, into: <<>>, do: <<word::big-32>>
    end
  end
end
