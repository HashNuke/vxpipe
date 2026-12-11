defmodule Vxpipe.CallEngine.Flow.KeypadAction do
  @moduledoc "A keypad action for the active participant. Participant references use flow keys, as in transfers."

  alias Vxpipe.CallEngine.Flow.Participant
  alias Vxpipe.CallEngine.Flow.VariableSchema
  alias Vxpipe.CallEngine.FlowValidation

  @keys ~w(1 2 3 4 5 6 7 8 9 0 * #)a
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

  def parse(value, kind, owner, path) do
    with {:ok, groups} <- fields(value, [:caller, :self], path),
         :ok <-
           check(
             kind == :human or not Map.has_key?(groups, :self),
             path ++ ["self"],
             "only human participants can press their own keys"
           ),
         {:ok, caller} <- fields(Map.get(groups, :caller, %{}), @keys, path ++ ["caller"]),
         {:ok, staff} <- fields(Map.get(groups, :self, %{}), @keys, path ++ ["self"]) do
      entries =
        for digit <- @keys,
            {presser, group} <- [caller: caller, self: staff],
            {:ok, value} <- [Map.fetch(group, digit)],
            do: {presser, Atom.to_string(digit), value}

      parse_entries(entries, kind, owner, path)
    end
  end

  defp parse_entries(entries, kind, owner, path) do
    Enum.reduce_while(entries, {:ok, []}, fn {presser, key, value}, {:ok, actions} ->
      location = path ++ [Atom.to_string(presser), key]

      with {:ok, item} <- fields(value, [:type, :section, :path, :participant], location),
           {:ok, target} <- target(item, kind, location) do
        pressed_by = if presser == :caller, do: :caller, else: owner
        action = struct!(__MODULE__, Map.merge(target, %{key: key, pressed_by: pressed_by}))
        {:cont, {:ok, [action | actions]}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, actions} -> {:ok, Enum.reverse(actions)}
      error -> error
    end
  end

  defp target(%{type: "transfer"} = item, _kind, path) do
    with {:ok, _} <- fields(item, [:type, :participant], path),
         {:ok, key} <- identifier(item[:participant], path ++ ["participant"]) do
      {:ok, %{type: :transfer, participant: key}}
    end
  end

  defp target(%{type: "variable"} = item, :agent, path) do
    with {:ok, _} <- fields(item, [:type, :section, :path], path),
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
      |> Enum.reduce_while(:ok, fn action, :ok ->
        validate_target(action, owner, participants, sections, [
          "participants",
          key,
          "keypad_actions",
          if(action.pressed_by == :caller, do: "caller", else: "self"),
          action.key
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

      {%{kind: :entry}, _} ->
        invalid(location, "cannot reference Entry")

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
