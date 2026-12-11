defmodule Vxpipe.CallEngine.Flow.KeypadAction do
  @moduledoc "A keypad action for the active participant. Participant references use flow keys, as in transfers."

  alias Vxpipe.CallEngine.Flow.Participant
  alias Vxpipe.CallEngine.Flow.VariableSchema
  alias Vxpipe.CallEngine.FlowValidation

  @keys ~w(0 1 2 3 4 5 6 7 8 9 * #)
  @enforce_keys [:type, :key, :pressed_by]
  defstruct @enforce_keys ++ [:participant, :section, :path]

  @type t :: %__MODULE__{
          type: :transfer | :variable,
          key: String.t(),
          pressed_by: :caller | String.t(),
          participant: nil | String.t(),
          section: nil | String.t(),
          path: nil | [String.t()]
        }

  def parse(rows, kind, owner, path) when is_list(rows) do
    rows
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {row, index}, {:ok, acc} ->
      location = path ++ [Integer.to_string(index)]

      with {:ok, action} <- row(row, kind, owner, location),
           :ok <- unique(action, acc, location) do
        {:cont, {:ok, [action | acc]}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, actions} -> {:ok, Enum.reverse(actions)}
      error -> error
    end
  end

  def parse(_, _, _, path), do: invalid(path, "must be an array")

  defp unique(action, previous, path) do
    if Enum.any?(previous, &(&1.key == action.key and &1.pressed_by == action.pressed_by)),
      do: invalid(path ++ ["key"], "must be unique for this presser"),
      else: :ok
  end

  defp row(value, kind, owner, path) do
    with {:ok, item} <-
           fields(value, [:key, :pressed_by, :type, :section, :path, :participant], path),
         :ok <- check(item[:key] in @keys, path ++ ["key"], "must be a keypad digit, * or #"),
         :ok <-
           check(
             item[:pressed_by] == "caller" or (kind == :human and item[:pressed_by] == owner),
             path ++ ["pressed_by"],
             "must reference the caller or the human participant owning this action"
           ),
         {:ok, target} <- target(item, kind, path) do
      presser = if item.pressed_by == "caller", do: :caller, else: owner
      {:ok, struct!(__MODULE__, Map.merge(target, %{key: item.key, pressed_by: presser}))}
    end
  end

  defp target(%{type: "transfer"} = item, _kind, path) do
    with {:ok, _} <- fields(item, [:key, :pressed_by, :type, :participant], path),
         {:ok, key} <- identifier(item[:participant], path ++ ["participant"]) do
      {:ok, %{type: :transfer, participant: key}}
    end
  end

  defp target(%{type: "variable"} = item, :agent, path) do
    with {:ok, _} <- fields(item, [:key, :pressed_by, :type, :section, :path], path),
         {:ok, section} <- identifier(item[:section], path ++ ["section"]),
         :ok <-
           check(
             is_list(item[:path]) and item.path != [] and Enum.all?(item.path, &is_binary/1),
             path ++ ["path"],
             "must list property names"
           ) do
      {:ok, %{type: :variable, section: section, path: item.path}}
    end
  end

  defp target(_, _, path),
    do: invalid(path ++ ["type"], "must be a supported action for this participant")

  def validate(participants, sections) do
    Enum.reduce_while(participants, :ok, fn {key, owner}, :ok ->
      owner.keypad_actions
      |> Enum.with_index()
      |> Enum.reduce_while(:ok, fn {action, index}, :ok ->
        validate_target(action, owner, participants, sections, [
          "participants",
          key,
          "keypad_actions",
          Integer.to_string(index)
        ])
        |> continue()
      end)
      |> continue()
    end)
  end

  defp validate_target(%{type: :transfer, participant: key}, owner, participants, _, path) do
    location = path ++ ["participant"]

    case {Map.get(participants, key), Participant.transfer_allowlist(owner)} do
      {nil, _allowlist} ->
        invalid(location, "references a missing participant")

      {target, nil} ->
        check(
          key != owner.flow_key and target.kind == :agent,
          location,
          "must reference another participant that is an agent"
        )

      {_target, allowlist} ->
        check(key in allowlist, location, "must be in this participant's transfers")
    end
  end

  defp validate_target(action, owner, _, sections, path) do
    with :ok <-
           check(
             Map.has_key?(sections, action.section),
             path ++ ["section"],
             "references a missing variable section"
           ),
         :ok <-
           check(
             owner.variable_permissions.grants[action.section] == :read_write,
             path ++ ["section"],
             "requires write permission"
           ) do
      schema = VariableSchema.property(Map.fetch!(sections, action.section).schema, action.path)

      check(
        match?(
          %{"type" => type} when type in ["boolean", ["boolean", "null"], ["null", "boolean"]],
          schema
        ),
        path ++ ["path"],
        "must reference a declared boolean property"
      )
    end
  end

  defp continue(:ok), do: {:cont, :ok}
  defp continue(error), do: {:halt, error}
  defp check(true, _, _), do: :ok
  defp check(false, path, reason), do: invalid(path, reason)

  defp fields(value, allowed, path),
    do: FlowValidation.normalize_map(value, allowed, :invalid_flow, "The flow is invalid.", path)

  defp identifier(value, path),
    do: FlowValidation.identifier(value, :invalid_flow, "The flow is invalid.", path)

  defp invalid(path, reason),
    do: FlowValidation.invalid(:invalid_flow, "The flow is invalid.", path, reason)
end
