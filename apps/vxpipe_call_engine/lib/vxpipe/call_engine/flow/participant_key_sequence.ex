defmodule Vxpipe.CallEngine.Flow.ParticipantKeySequence do
  @moduledoc "Per-flow short participant key allocation (p1, p2, ...) and watermark helpers."

  alias Vxpipe.CallEngine.FlowValidation

  @max 9_007_199_254_740_991
  @pattern ~r/\Ap([1-9][0-9]{0,15})\z/

  @spec max() :: pos_integer()
  def max, do: @max

  def from_optional(:error, _participants, _editable?), do: {:ok, nil}

  def from_optional({:ok, _value}, _participants, false),
    do: invalid("is not supported in this schema version")

  def from_optional({:ok, value}, participants, true) do
    minimum = max_occupied(participants)

    cond do
      not valid_sequence?(value) ->
        invalid("must be an integer between 0 and #{@max}")

      value < minimum ->
        invalid("must be at least #{minimum} to cover allocated participant keys")

      true ->
        {:ok, value}
    end
  end

  defp invalid(reason),
    do:
      FlowValidation.invalid(
        :invalid_flow,
        "The flow is invalid.",
        ["participant_key_sequence"],
        reason
      )

  @spec generated_number(String.t()) :: {:ok, pos_integer()} | :error
  def generated_number(ref) when is_binary(ref) do
    case Regex.run(@pattern, ref, capture: :all_but_first) do
      [digits] ->
        case Integer.parse(digits) do
          {number, ""} when number >= 1 and number <= @max -> {:ok, number}
          _ -> :error
        end

      _ ->
        :error
    end
  end

  def generated_number(_ref), do: :error

  @spec occupied_numbers(map()) :: [pos_integer()]
  def occupied_numbers(participants) when is_map(participants) do
    participants
    |> Map.keys()
    |> Enum.reduce([], fn key, acc ->
      string_key = if is_atom(key), do: Atom.to_string(key), else: key

      case generated_number(string_key) do
        {:ok, number} -> [number | acc]
        :error -> acc
      end
    end)
  end

  def occupied_numbers(_participants), do: []

  @spec max_occupied(map()) :: non_neg_integer()
  def max_occupied(participants) do
    case occupied_numbers(participants) do
      [] -> 0
      numbers -> Enum.max(numbers)
    end
  end

  @spec valid_sequence?(term()) :: boolean()
  def valid_sequence?(value) when is_integer(value) and value >= 0 and value <= @max, do: true
  def valid_sequence?(_value), do: false
end
