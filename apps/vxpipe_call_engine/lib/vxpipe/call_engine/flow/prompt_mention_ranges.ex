defmodule Vxpipe.CallEngine.Flow.PromptMentionRanges do
  @moduledoc false

  @spec validate(String.t(), [map()], [tuple()], [String.t()]) ::
          :ok | {:error, {[String.t()], String.t()}}
  def validate(prompt, mentions, literals, base_path)
      when is_binary(prompt) and is_list(mentions) do
    size = byte_size(prompt)

    mentions
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, 0, literals}, fn {mention, index},
                                                {:ok, previous_end, remaining} ->
      path = base_path ++ [Integer.to_string(index)]

      with {:ok, start, finish, text} <- shape(mention, path),
           :ok <- order(start, finish, previous_end, path),
           :ok <- bounds(start, finish, size, path),
           :ok <- boundaries(prompt, start, finish, path),
           :ok <- slice(prompt, start, finish, text, path),
           remaining = Enum.drop_while(remaining, fn {_left, right} -> right <= start end),
           :ok <- editable_range(prompt, start, finish, remaining, path) do
        {:cont, {:ok, finish, remaining}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, _, _} -> :ok
      error -> error
    end
  end

  defp shape(mention, path) when is_map(mention) do
    start = Map.get(mention, :start)
    finish = Map.get(mention, :end)
    text = Map.get(mention, :text)
    kind = Map.get(mention, :kind)

    cond do
      not (is_integer(start) and start >= 0) ->
        invalid(path ++ ["start"], "must be a non-negative integer")

      not (is_integer(finish) and finish >= 0) ->
        invalid(path ++ ["end"], "must be a non-negative integer")

      not is_binary(text) or not String.valid?(text) ->
        invalid(path ++ ["text"], "must be a non-empty string")

      kind not in [:participant, :variable, :tool] ->
        invalid(path ++ ["kind"], "must be a supported value")

      kind == :participant and not valid_participant_shape?(mention) ->
        invalid(path, "contains unsupported mention attributes")

      kind == :variable and not valid_variable_shape?(mention) ->
        invalid(path, "contains unsupported mention attributes")

      kind == :tool and not valid_tool_shape?(mention) ->
        invalid(path, "contains unsupported mention attributes")

      true ->
        {:ok, start, finish, text}
    end
  end

  defp shape(_mention, path) do
    invalid(path, "must be an object")
  end

  defp valid_participant_shape?(mention) do
    keys = Map.keys(mention) |> MapSet.new()
    base = MapSet.new([:start, :end, :text, :kind, :participant_ref])
    qualified = MapSet.new([:start, :end, :text, :kind, :participant_ref, :syntax])

    keys == base or keys == qualified
  end

  defp valid_variable_shape?(mention) do
    keys = Map.keys(mention) |> MapSet.new()
    keys == MapSet.new([:start, :end, :text, :kind, :section, :field])
  end

  defp valid_tool_shape?(mention) do
    keys = Map.keys(mention) |> MapSet.new()
    keys == MapSet.new([:start, :end, :text, :kind, :tool_ref, :target])
  end

  defp order(start, finish, prev_end, path) do
    cond do
      start >= finish ->
        invalid(path, "must have start less than end")

      start < prev_end ->
        invalid(path, "must be sorted and non-overlapping")

      true ->
        :ok
    end
  end

  defp bounds(start, finish, size, path) do
    if start >= 0 and finish <= size do
      :ok
    else
      invalid(path, "must be within the prompt bytes")
    end
  end

  defp boundaries(prompt, start, finish, path) do
    if boundary?(prompt, start) and boundary?(prompt, finish) do
      :ok
    else
      invalid(path, "must align to character boundaries")
    end
  end

  defp slice(prompt, start, finish, text, path) do
    if :binary.part(prompt, start, finish - start) == text do
      :ok
    else
      invalid(path ++ ["text"], "must match the prompt slice")
    end
  end

  defp editable_range(prompt, start, finish, ranges, path) do
    cond do
      escaped?(prompt, start) -> invalid(path, "must not bind an escaped trigger")
      email_context?(prompt, start) -> invalid(path, "must not bind inside an email address")
      overlaps?(ranges, finish) -> invalid(path, "must not bind inside a literal range")
      true -> :ok
    end
  end

  # The caller validates the prompt's UTF-8 once before validating byte ranges.
  defp boundary?(prompt, offset),
    do: offset == byte_size(prompt) or :binary.at(prompt, offset) not in 0x80..0xBF

  defp escaped?(_prompt, 0), do: false

  defp escaped?(prompt, offset),
    do: :binary.at(prompt, offset - 1) == ?\\ and not escaped?(prompt, offset - 1)

  defp overlaps?([{left, _right} | _], finish), do: left < finish
  defp overlaps?([], _finish), do: false

  defp email_context?(prompt, start) when is_integer(start) and start > 0 do
    size = byte_size(prompt)

    if start < size and :binary.at(prompt, start) == ?@ do
      prev = :binary.at(prompt, start - 1)

      (prev >= ?a and prev <= ?z) or (prev >= ?A and prev <= ?Z) or (prev >= ?0 and prev <= ?9) or
        prev in [?., ?_, ?%, ?+, ?-]
    else
      false
    end
  end

  defp email_context?(_prompt, _start), do: false

  defp invalid(path, reason), do: {:error, {path, reason}}
end
