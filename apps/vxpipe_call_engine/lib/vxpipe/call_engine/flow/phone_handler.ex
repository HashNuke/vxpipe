defmodule Vxpipe.CallEngine.Flow.PhoneHandler do
  @moduledoc "Explicit incoming staff routing. Only Entry may consume the optional backup."
  alias Vxpipe.CallEngine.FlowValidation
  @path ["incoming_call", "phone_handler"]
  defstruct [:fallback]
  @type t :: %__MODULE__{fallback: String.t() | nil}

  def parse(%{phone_handler: raw}) do
    with {:ok, input} <-
           FlowValidation.normalize_map(
             raw,
             [:fallback],
             :invalid_flow,
             "The flow is invalid.",
             @path
           ) do
      case input do
        %{fallback: key} ->
          with {:ok, key} <-
                 FlowValidation.identifier(
                   key,
                   :invalid_flow,
                   "The flow is invalid.",
                   @path ++ ["fallback"]
                 ) do
            {:ok, %__MODULE__{fallback: key}}
          end

        _ ->
          {:ok, %__MODULE__{}}
      end
    end
  end

  def parse(_), do: {:ok, nil}
  def backup(nil), do: nil
  def backup(%__MODULE__{fallback: key}), do: key

  def validate(direction, participants) do
    caller = Map.fetch!(participants, direction.caller)
    primary = Map.fetch!(participants, direction.handled_by)
    key = direction.phone_handler.fallback
    backup = Map.get(participants, key)

    cond do
      not fixed?(primary) ->
        invalid(@path, "Choose a staff phone with a fixed destination.")

      same?(caller, primary) ->
        invalid(direction.handler_path, "Choose a phone other than the incoming number.")

      is_nil(key) or match?(%{kind: :agent}, backup) ->
        :ok

      not fixed?(backup) or same?(primary, backup) or same?(caller, backup) ->
        invalid(@path ++ ["fallback"], "Choose a different staff phone or agent.")

      true ->
        :ok
    end
  end

  def eligible?(mode, admission, fixed), do: mode == :dial and admission == :transfer and fixed

  defp fixed?(%{kind: :human, connection: c}),
    do: eligible?(c.mode, c.admission, is_binary(c.number))

  defp fixed?(_), do: false
  defp same?(a, b), do: a.connection.number == b.connection.number

  defp invalid(path, reason),
    do: FlowValidation.invalid(:invalid_flow, "The flow is invalid.", path, reason)

  # As with agent capabilities, validate every declared screened route, even
  # when its owner is currently disconnected in the editor.
  def direct_only?(%{phone_handler: %__MODULE__{fallback: backup}} = flow_definition, key) do
    key in [flow_definition.entry_receiver, backup] and
      not Enum.any?(flow_definition.participants, fn {_, p} ->
        (p.kind == :agent and key in p.transfers) or
          Enum.any?(p.keypad_actions, &(&1.participant == key))
      end) and flow_definition.transfer_policy.recovery_destination != key
  end

  def direct_only?(_, _), do: false
end
